import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

@MainActor
final class LocalControlEndpointTests: XCTestCase {
  func testDiscoveryRecordIsPublishedOnlyAfterSocketIsAccepting() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid())
    )
    let publication = try store.preparePublication(
      appBootID: "boot-1",
      instanceID: "instance-1",
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: ["app.ping"],
      actions: []
    )

    XCTAssertFalse(FileManager.default.fileExists(atPath: store.discoveryRecordURL.path))
    let server = LocalControlSocketServer(
      socketPath: publication.socketPath,
      handler: { data in
        let request = try LocalControlRequest.decode(from: data)
        return LocalControlResponse.success(requestID: request.requestID).encoded()
      }
    )
    try await server.start()
    _ = try await LocalControlSocketServer.sendOneRequest(
      to: publication.socketPath,
      request: Self.appPingRequest()
    )
    try store.publish(publication)
    defer {
      server.stop()
      store.cleanUp(publication)
    }

    XCTAssertTrue(FileManager.default.fileExists(atPath: store.discoveryRecordURL.path))
    let record = try XCTUnwrap(store.readDiscoveryRecord())
    XCTAssertEqual(record.socketPath, publication.socketPath)
  }

  func testStaleCleanupRemovesOnlyOwnedDeadIbudoSockets() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let regularPath = directory.url.appendingPathComponent("regular").path
    FileManager.default.createFile(atPath: socketPath, contents: Data())
    FileManager.default.createFile(atPath: regularPath, contents: Data())
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: 501,
      metadata: { path in
        switch path {
        case socketPath:
          LocalControlEndpointFileMetadata(
            ownerUserID: 501,
            kind: .socket,
            modificationDate: Date(),
            processID: 90
          )
        case regularPath:
          LocalControlEndpointFileMetadata(
            ownerUserID: 501,
            kind: .regular,
            modificationDate: Date()
          )
        default:
          nil
        }
      },
      processIsAlive: { _ in false }
    )

    let removed = try store.removeStaleSocketIfSafe(atPath: socketPath)
    let refused = try store.removeStaleSocketIfSafe(atPath: regularPath)

    XCTAssertTrue(removed)
    XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    XCTAssertFalse(refused)
    XCTAssertTrue(FileManager.default.fileExists(atPath: regularPath))
  }

  func testStaleCleanupRefusesLiveAndOwnerMismatchedSockets() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let livePath = directory.url.appendingPathComponent("live.sock").path
    let foreignPath = directory.url.appendingPathComponent("foreign.sock").path
    FileManager.default.createFile(atPath: livePath, contents: Data())
    FileManager.default.createFile(atPath: foreignPath, contents: Data())
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: 501,
      metadata: { path in
        switch path {
        case livePath:
          LocalControlEndpointFileMetadata(
            ownerUserID: 501,
            kind: .socket,
            modificationDate: Date(),
            processID: 91
          )
        case foreignPath:
          LocalControlEndpointFileMetadata(
            ownerUserID: 502,
            kind: .socket,
            modificationDate: Date(),
            processID: 92
          )
        default:
          nil
        }
      },
      processIsAlive: { $0 == 91 }
    )

    XCTAssertFalse(try store.removeStaleSocketIfSafe(atPath: livePath))
    XCTAssertFalse(try store.removeStaleSocketIfSafe(atPath: foreignPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: livePath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreignPath))
  }

  func testStaleCleanupRefusesOwnedSocketWithUnknownLiveness() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("unknown.sock").path
    FileManager.default.createFile(atPath: socketPath, contents: Data())
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: 501,
      metadata: { path in
        guard path == socketPath else {
          return nil
        }
        return LocalControlEndpointFileMetadata(
          ownerUserID: 501,
          kind: .socket,
          modificationDate: Date(),
          processID: nil
        )
      },
      processIsAlive: { _ in false }
    )

    XCTAssertFalse(try store.removeStaleSocketIfSafe(atPath: socketPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
  }

  func testDefaultStaleCleanupUsesDiscoveryRecordPIDForOwnedSocket() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    try LocalControlSocketServer.withSockaddr(path: socketPath) { pointer, length in
      XCTAssertEqual(Darwin.bind(descriptor, pointer, length), 0)
    }
    close(descriptor)
    let discoveryRecordURL = directory.url.appendingPathComponent("endpoint.json")
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: discoveryRecordURL,
      currentUserID: Int(getuid()),
      processIsAlive: { $0 != 9_432 }
    )
    let publication = try store.preparePublication(
      appBootID: "boot-1",
      instanceID: "instance-1",
      bundleID: "com.ibudo.tests",
      pid: 9_432,
      capabilities: ["app.ping"],
      actions: []
    )
    try store.publish(publication)

    XCTAssertTrue(try store.removeStaleSocketIfSafe(atPath: socketPath))
    XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
  }

  func testSocketStartupFailureLeavesRegularFileAtSocketPath() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let marker = Data("not a socket".utf8)
    FileManager.default.createFile(atPath: socketPath, contents: marker)
    let server = LocalControlSocketServer(socketPath: socketPath) { _ in
      LocalControlResponse.success(requestID: nil).encoded()
    }

    do {
      try await server.start()
      XCTFail("Expected bind failure")
    } catch {
      XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))
      XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: socketPath)), marker)
    }
  }

  func testEndpointStartupFallsBackToLaterCandidateAfterBindFailure() throws {
    let first = try LocalControlEndpointTestDirectory()
    let second = try LocalControlEndpointTestDirectory()
    let firstSocketPath = first.url.appendingPathComponent("c.sock").path
    FileManager.default.createFile(atPath: firstSocketPath, contents: Data("occupied".utf8))
    let store = LocalControlDiscoveryStore(
      candidates: [first.url, second.url],
      discoveryRecordURL: second.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid())
    )
    let identity = LocalControlRuntimeIdentity(appBootID: "boot-1", instanceID: "instance-1")
    let fixture = LocalControlEndpointFixture()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()

    let endpoint = try LocalControlEndpointRuntime.start(
      store: store,
      identity: identity,
      workspaceStore: fixture.workspaceStore,
      dispatcher: ActionDispatcher(registry: LocalControlEndpointFixture.registry()),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: ["app.ping"],
      actions: [],
      makeServer: { publication, handler, rejectionRecorder in
        LocalControlSocketServer(
          socketPath: publication.socketPath,
          rejectionRecorder: rejectionRecorder,
          handler: handler
        )
      }
    )
    defer { endpoint.stop() }

    let record = try XCTUnwrap(store.readDiscoveryRecord())
    XCTAssertEqual(record.socketPath, second.url.appendingPathComponent("c.sock").path)
    XCTAssertEqual(record.instanceID, "instance-1")
    XCTAssertTrue(FileManager.default.fileExists(atPath: firstSocketPath))
  }

  func testCleanupLeavesDiscoveryRecordOwnedByDifferentPublication() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let oldSocketPath = directory.url.appendingPathComponent("c.sock").path
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid()),
      metadata: { path in
        guard path == oldSocketPath else { return nil }
        return LocalControlEndpointFileMetadata(
          ownerUserID: Int(getuid()),
          kind: .socket,
          modificationDate: Date(),
          processID: getpid()
        )
      }
    )
    let oldPublication = try store.preparePublication(
      appBootID: "boot-1",
      instanceID: "old-instance",
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: [],
      actions: []
    )
    try Data("newer live socket placeholder".utf8).write(
      to: URL(fileURLWithPath: oldPublication.socketPath))
    let newerRecord = LocalControlDiscoveryRecord(
      protocolName: LocalControlProtocol.name,
      schemaVersion: LocalControlProtocol.schemaVersion,
      appBootID: "boot-2",
      instanceID: "new-instance",
      pid: getpid(),
      bundleID: "com.ibudo.tests",
      socketPath: directory.url.appendingPathComponent("new.sock").path,
      startedAt: Date(),
      capabilities: [],
      actions: []
    )
    try JSONEncoder.localControl.encode(newerRecord).write(to: store.discoveryRecordURL)

    store.cleanUp(oldPublication)

    let remainingRecord = try XCTUnwrap(store.readDiscoveryRecord())
    XCTAssertEqual(remainingRecord.instanceID, newerRecord.instanceID)
    XCTAssertEqual(remainingRecord.socketPath, newerRecord.socketPath)
    XCTAssertTrue(FileManager.default.fileExists(atPath: oldPublication.socketPath))
  }

  func testLongTemporaryDirectoryDoesNotProduceOverLimitSocketPath() throws {
    let longDirectory = URL(fileURLWithPath: "/" + String(repeating: "x", count: 140))
    let validDirectory = try LocalControlEndpointTestDirectory()
    let attempts = LocalControlEndpointAttemptRecorder()
    let store = LocalControlDiscoveryStore(
      candidates: [longDirectory, validDirectory.url],
      discoveryRecordURL: validDirectory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid()),
      createDirectory: { url in
        attempts.record(url.path)
        if url == validDirectory.url {
          try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
      }
    )

    let publication = try store.preparePublication(
      appBootID: "boot-1",
      instanceID: "instance-1",
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: [],
      actions: []
    )

    XCTAssertEqual(publication.socketPath, validDirectory.url.appendingPathComponent("c.sock").path)
    XCTAssertEqual(attempts.paths, [validDirectory.url.path])
  }

  func testSockaddrLengthUsesDarwinSunPathOffsetAndSetsSunLen() throws {
    let path = "/tmp/ibudo-len/c.sock"
    try LocalControlSocketServer.withSockaddr(path: path) { pointer, length in
      let expectedLength = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + path.utf8.count + 1
      let unixAddress = pointer.withMemoryRebound(to: sockaddr_un.self, capacity: 1) {
        $0.pointee
      }

      XCTAssertEqual(Int(length), expectedLength)
      XCTAssertEqual(Int(unixAddress.sun_len), expectedLength)
    }
  }

  func testEndpointStartupDegradesOnlyAfterEveryShortCandidateFails() throws {
    let first = URL(fileURLWithPath: "/tmp/ibudo-short-one")
    let second = URL(fileURLWithPath: "/tmp/ibudo-short-two")
    let store = LocalControlDiscoveryStore(
      candidates: [first, second],
      discoveryRecordURL: second.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid()),
      createDirectory: { _ in throw CocoaError(.fileWriteNoPermission) }
    )

    XCTAssertThrowsError(
      try store.preparePublication(
        appBootID: "boot-1",
        instanceID: "instance-1",
        bundleID: "com.ibudo.tests",
        pid: getpid(),
        capabilities: [],
        actions: []
      )
    ) { error in
      XCTAssertEqual(error as? LocalControlDiscoveryStore.StartupError, .noUsableRuntimeDirectory)
    }
  }

  func testLiveSocketHandlesSingleAppPingRequest() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let server = LocalControlSocketServer(socketPath: socketPath) { data in
      let request = try LocalControlRequest.decode(from: data)
      guard case .endpoint(.appPing) = request.intent else {
        return LocalControlResponse.failure(requestID: request.requestID, code: .invalidRequest)
          .encoded()
      }
      return LocalControlResponse.success(
        requestID: request.requestID,
        body: ["pong": .bool(true)]
      ).encoded()
    }
    try await server.start()
    defer { server.stop() }

    let response = try await LocalControlSocketServer.sendOneRequest(
      to: socketPath,
      request: Self.appPingRequest()
    )

    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.requestID, "ping-1")
    XCTAssertEqual(response.body?["pong"], LocalControlJSONValue.bool(true))
  }

  func testAcceptedClientDescriptorDisablesSIGPIPE() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let acceptedDescriptor = LocalControlAcceptedDescriptorRecorder()
    let server = LocalControlSocketServer(
      socketPath: socketPath,
      configureAcceptedClient: { descriptor in
        acceptedDescriptor.record(descriptor)
        try LocalControlSocketServer.disableSIGPIPE(on: descriptor)
      }
    ) { data in
      let request = try LocalControlRequest.decode(from: data)
      return LocalControlResponse.success(requestID: request.requestID).encoded()
    }
    try await server.start()
    defer { server.stop() }

    _ = try await LocalControlSocketServer.sendOneRequest(
      to: socketPath,
      request: Self.appPingRequest()
    )

    XCTAssertEqual(acceptedDescriptor.count, 1)
  }

  func testPeerCredentialRejectionEmitsRuntimeTrace() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let fixture = LocalControlEndpointFixture()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid())
    )
    let mismatchedUserID = getuid() == uid_t.max ? getuid() - 1 : getuid() + 1
    let endpoint = try LocalControlEndpointRuntime.start(
      store: store,
      identity: fixture.identity,
      workspaceStore: fixture.workspaceStore,
      dispatcher: ActionDispatcher(registry: LocalControlEndpointFixture.registry()),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: LocalControlActionAllowlist.allowedEndpointIntents.map(\.rawValue),
      actions: LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue),
      makeServer: { publication, handler, rejectionRecorder in
        LocalControlSocketServer(
          socketPath: publication.socketPath,
          expectedPeerUserID: mismatchedUserID,
          rejectionRecorder: rejectionRecorder,
          handler: handler
        )
      }
    )
    defer { endpoint.stop() }
    let record = try XCTUnwrap(store.readDiscoveryRecord())

    let response = try await LocalControlSocketServer.sendOneRequest(
      to: record.socketPath,
      request: Self.appPingRequest()
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .unauthorizedSource)
    let trace = try XCTUnwrap(
      lines.lines.first { $0.contains("\"name\":\"local_control.request\"") })
    XCTAssertTrue(trace.contains("\"local_control.rejection_stage\":\"transport\""))
    XCTAssertTrue(trace.contains("\"control.error_code\":\"unauthorized_source\""))
  }

  func testSocketReadDeadlineIsOverallNotPerChunk() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let server = LocalControlSocketServer(
      socketPath: socketPath,
      readDeadline: 0.05,
      dispatchDeadline: 0.5
    ) { _ in
      LocalControlResponse.success(requestID: nil).encoded()
    }
    try await server.start()
    defer { server.stop() }

    let response = try await Self.sendChunkedRequest(
      to: socketPath,
      chunks: [Data("{".utf8)],
      delayBetweenChunks: 0.12
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .timeout)
  }

  func testDispatchDeadlineReturnsTimeoutPromptlyForNonCooperativeHandler() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("c.sock").path
    let server = LocalControlSocketServer(
      socketPath: socketPath,
      readDeadline: 0.5,
      dispatchDeadline: 0.05
    ) { _ in
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
          continuation.resume()
        }
      }
      return LocalControlResponse.success(requestID: "late").encoded()
    }
    try await server.start()
    defer { server.stop() }

    let start = Date()
    let response = try await LocalControlSocketServer.sendOneRequest(
      to: socketPath,
      request: Self.appPingRequest()
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .timeout)
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.3)
  }

  func testEndpointHandlerDoesNotRunAfterQueuedMainActorTimeout() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let fixture = LocalControlEndpointFixture()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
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
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: LocalControlActionAllowlist.allowedEndpointIntents.map(\.rawValue),
      actions: LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue),
      makeServer: { publication, handler, rejectionRecorder in
        LocalControlSocketServer(
          socketPath: publication.socketPath,
          dispatchDeadline: 0.05,
          rejectionRecorder: rejectionRecorder,
          handler: handler
        )
      }
    )
    defer { endpoint.stop() }
    let record = try XCTUnwrap(store.readDiscoveryRecord())
    let request = try Self.appPingRequest(requestID: "queued-timeout")

    let responseTask = Task.detached {
      try await LocalControlSocketServer.sendOneRequest(
        to: record.socketPath,
        request: request
      )
    }
    Self.blockCurrentThread(for: 0.12)
    let response = try await responseTask.value
    try await Task.sleep(nanoseconds: 100_000_000)

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .timeout)
    XCTAssertFalse(lines.lines.contains { $0.contains("\"request.id\":\"queued-timeout\"") })
    XCTAssertTrue(
      lines.lines.contains { $0.contains("\"local_control.rejection_stage\":\"transport\"") })
  }

  func testLocalControlBindFailureDoesNotPreventRuntimeOrTerminalLaunch() throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let adapter = RecordingRuntimeMetadataTerminalAdapter()

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in
        throw LocalControlDiscoveryStore.StartupError.noUsableRuntimeDirectory
      }
    )

    XCTAssertEqual(adapter.prepareCallCount, 1)
    XCTAssertNotNil(runtime.workspaceTabStore.selectedTab)
    XCTAssertTrue(lines.lines.contains { $0.contains("\"name\":\"startup.local_control\"") })
  }

  func testRuntimeContextGenerationAdvancesAfterMutatingDispatch() throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let workspace = try XCTUnwrap(runtime.workspaceStore.selectedWorkspace)
    let tab = try XCTUnwrap(workspace.tabStore.selectedTab)
    let paneID = try XCTUnwrap(tab.focusState.selectedPaneContentID)
    let address = try Self.address(
      workspace: workspace.id,
      tab: tab.id,
      pane: paneID,
      appBootID: runtime.localControlRuntimeIdentity.appBootID,
      contextGeneration: runtime.localControlRuntimeIdentity.contextGeneration
    )
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: runtime.workspaceStore,
        identity: runtime.localControlRuntimeIdentity
      ),
      dispatcher: runtime.commandRoutingRuntime.dispatcher
    )

    XCTAssertNil(
      bridge.normalizedAction(
        requestID: "before-mutation",
        address: address,
        kind: LocalControlActionIntentKind.availability,
        request: ActionRequest(id: "pane.toggle_maximize")
      ).failure
    )

    runtime.postDispatchObserver?(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string(tab.id.rawValue),
          "pane_id": .string(paneID.rawValue),
        ]
      ),
      ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )

    XCTAssertEqual(
      runtime.localControlRuntimeIdentity.contextGeneration, address.contextGeneration! + 1)
    let stale = bridge.normalizedAction(
      requestID: "after-mutation",
      address: address,
      kind: LocalControlActionIntentKind.availability,
      request: ActionRequest(id: "pane.toggle_maximize")
    )
    XCTAssertEqual(stale.failure?.code, .staleRequest)
    XCTAssertEqual(stale.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testRuntimeContextGenerationAdvancesAfterLocalControlWorkspaceTabSelect() throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let workspace = try XCTUnwrap(runtime.workspaceStore.selectedWorkspace)
    let firstTab = try XCTUnwrap(workspace.tabStore.selectedTab)
    guard case .created(let secondTabID) = workspace.tabStore.createTab() else {
      return XCTFail("Expected workspace tab creation to succeed")
    }
    XCTAssertEqual(workspace.tabStore.selectTab(firstTab.id), .selected(firstTab.id))
    let contextGeneration = runtime.localControlRuntimeIdentity.contextGeneration
    let rawAddress = Self.rawAddress(
      workspace: workspace.id,
      tab: secondTabID,
      pane: nil,
      appBootID: runtime.localControlRuntimeIdentity.appBootID,
      contextGeneration: contextGeneration
    )
    let endpoint = LocalControlEndpoint(
      identity: runtime.localControlRuntimeIdentity,
      workspaceStore: runtime.workspaceStore,
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: runtime.workspaceStore,
          identity: runtime.localControlRuntimeIdentity
        ),
        dispatcher: runtime.commandRoutingRuntime.dispatcher,
        runAction: { request, context, confirmation in
          XCTAssertEqual(confirmation, .none)
          return CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
            request,
            context: context,
            runtime: runtime.commandRoutingRuntime,
            source: "local_control",
            tracing: ActionDispatchTraceContext(
              runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
            ),
            confirmAction: { _, _, _ in false },
            postDispatchObserver: runtime.postDispatchObserver
          )
        }
      ),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        identity: runtime.localControlRuntimeIdentity
      )
    )
    let requestData = try JSONSerialization.data(
      withJSONObject: Self.request(
        address: rawAddress,
        intent: ["kind": "action.run", "action_id": "workspace_tab.select"],
        requestID: "select-target-tab"
      )
    )

    let response = try JSONDecoder.localControl.decode(
      LocalControlResponse.self,
      from: endpoint.handle(requestData)
    )

    XCTAssertTrue(response.ok)
    XCTAssertEqual(workspace.tabStore.selectedTabID, secondTabID)
    XCTAssertEqual(runtime.localControlRuntimeIdentity.contextGeneration, contextGeneration + 1)
    let staleAddress = try Self.address(
      workspace: workspace.id,
      tab: secondTabID,
      pane: nil,
      appBootID: runtime.localControlRuntimeIdentity.appBootID,
      contextGeneration: contextGeneration
    )
    let stale = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: runtime.workspaceStore,
        identity: runtime.localControlRuntimeIdentity
      ),
      dispatcher: runtime.commandRoutingRuntime.dispatcher
    ).normalizedAction(
      requestID: "stale-select",
      address: staleAddress,
      kind: LocalControlActionIntentKind.availability,
      request: ActionRequest(id: "workspace_tab.select")
    )
    XCTAssertEqual(stale.failure?.code, .staleRequest)
    XCTAssertEqual(stale.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testEndpointOwnedIntentsReturnContractFields() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let ping = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "app.ping"], requestID: "ping-contract")
    )
    XCTAssertTrue(ping.ok)
    XCTAssertEqual(ping.body?["protocol"], .string(LocalControlProtocol.name))
    XCTAssertEqual(ping.body?["schema_version"], .number(1))
    XCTAssertEqual(ping.body?["app_boot_id"], .string("boot-1"))
    XCTAssertEqual(ping.body?["instance_id"], .string("instance-1"))
    XCTAssertEqual(ping.body?["ready"], .bool(true))

    let identify = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "app.identify"], requestID: "identify-contract")
    )
    XCTAssertTrue(identify.ok)
    XCTAssertEqual(identify.body?["bundle_id"], .string("com.ibudo.tests"))
    XCTAssertEqual(
      identify.body?["selected_workspace"]?.objectValue?["handle"], .string("workspace:base"))
    XCTAssertEqual(identify.body?["selected_tab"]?.objectValue?["handle"], .string("tab:tab-one-a"))
    XCTAssertEqual(
      identify.body?["selected_pane"]?.objectValue?["handle"], .string("pane:pane-one-a-1"))
    XCTAssertEqual(
      identify.body?["delivery_target_pane"]?.objectValue?["handle"],
      .string("pane:pane-one-a-1"))
    XCTAssertEqual(identify.body?["keyboard_owner_pane"], .null)
    XCTAssertEqual(identify.body?["focused_pane"], .null)
    XCTAssertTrue(
      identify.body?["capabilities"]?.arrayValue?.contains(.string("action.run")) == true)
    XCTAssertTrue(
      identify.body?["capabilities"]?.arrayValue?.contains(.string("action.availability"))
        == true)
    XCTAssertFalse(
      identify.body?["capabilities"]?.arrayValue?.contains(.string("pane.focus")) == true)

    let capabilities = try fixture.response(
      from: endpoint,
      request: Self.request(intent: ["kind": "app.capabilities"], requestID: "cap-contract")
    )
    XCTAssertTrue(capabilities.ok)
    XCTAssertEqual(capabilities.body?["schema_version"], .number(1))
    XCTAssertTrue(
      capabilities.body?["endpoint_intents"]?.arrayValue?.contains(.string("context.current"))
        == true)
    XCTAssertTrue(
      capabilities.body?["endpoint_intents"]?.arrayValue?.contains(.string("action.run")) == true)
    XCTAssertTrue(
      capabilities.body?["endpoint_intents"]?.arrayValue?.contains(.string("action.availability"))
        == true)
    XCTAssertTrue(
      capabilities.body?["action_ids"]?.arrayValue?.contains(.string("pane.focus")) == true)
    XCTAssertFalse(
      capabilities.body?["action_ids"]?.arrayValue?.contains(.string("action.run")) == true)
  }

  func testEndpointOwnedPaneAddressRequiresFreshness() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    for kind in ["app.ping", "app.identify", "app.capabilities"] {
      var staleAddress = fixture.validPaneAddress()
      staleAddress["context_generation"] = fixture.identity.contextGeneration + 1

      let response = try fixture.response(
        from: endpoint,
        request: Self.request(
          address: staleAddress,
          intent: ["kind": kind],
          requestID: "\(kind)-stale-pane"
        )
      )

      XCTAssertFalse(response.ok)
      XCTAssertEqual(response.error?.code, .staleRequest)
      XCTAssertEqual(response.error?.diagnosticCode, "context_generation_mismatch")
    }
  }

  func testEndpointRejectsInvalidMalformedProtocolAndSourceBeforeResolution() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let invalidJSON = try fixture.responseData(from: endpoint, data: Data("{".utf8))
    XCTAssertEqual(invalidJSON.error?.code, .invalidJSON)

    let malformed = try fixture.response(
      from: endpoint,
      request: [
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "bad",
        "source": ["kind": "helper", "tool": "tests"],
      ]
    )
    XCTAssertEqual(malformed.error?.code, .invalidRequest)
    XCTAssertEqual(malformed.requestID, "bad")

    let unsupportedProtocol = try fixture.response(
      from: endpoint,
      request: Self.request(
        protocolName: "other",
        intent: ["kind": "app.ping"],
        requestID: "bad-protocol"
      )
    )
    XCTAssertEqual(unsupportedProtocol.error?.code, .unsupportedProtocol)
    XCTAssertEqual(unsupportedProtocol.requestID, "bad-protocol")

    let missingSource = try fixture.response(
      from: endpoint,
      request: [
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "missing-source",
        "intent": ["kind": "app.ping"],
      ]
    )
    XCTAssertEqual(missingSource.error?.code, .unauthorizedSource)
    XCTAssertEqual(missingSource.requestID, "missing-source")

    let malformedSource = try fixture.response(
      from: endpoint,
      request: Self.request(source: ["kind": "helper", "tool": ""], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(malformedSource.error?.code, .unauthorizedSource)
    XCTAssertEqual(malformedSource.error?.diagnosticCode, "malformed_source")

    let unsupportedSource = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "daemon", "tool": "tests"], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(unsupportedSource.error?.code, .unsupportedSource)

    let untrustedTool = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "bad tool"], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(untrustedTool.error?.code, .unauthorizedSource)

    let unsupportedTool = try fixture.response(
      from: fixture.endpoint(
        sourcePolicy: LocalControlSourcePolicy(unsupportedTools: ["old-helper"])),
      request: Self.request(
        source: ["kind": "helper", "tool": "old-helper"], intent: ["kind": "app.ping"])
    )
    XCTAssertEqual(unsupportedTool.error?.code, .unsupportedSource)
  }

  func testActionAvailabilityDoesNotRunHandlerAndRunDispatchesWithoutUsage() throws {
    let fixture = LocalControlEndpointFixture()
    let handlerCalls = LocalControlEndpointCounter()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(
          id: "pane.focus",
          fields: [
            "workspace_tab_id": ActionPayloadField(.string),
            "pane_id": ActionPayloadField(.string),
          ],
          handler: { request, _, _ in
            handlerCalls.increment()
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          })
      ]))
    let endpoint = fixture.endpoint(dispatcher: dispatcher)
    let address = fixture.validPaneAddress()

    let availability = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address,
        intent: ["kind": "action.availability", "action_id": "pane.focus"],
        requestID: "availability"
      )
    )
    XCTAssertTrue(availability.ok)
    XCTAssertEqual(handlerCalls.value, 0)

    let run = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address,
        intent: ["kind": "action.run", "action_id": "pane.focus"],
        requestID: "run"
      )
    )
    XCTAssertTrue(run.ok)
    XCTAssertEqual(handlerCalls.value, 1)
  }

  func testActionRunDispatchesWithLocalControlSourceTrace() throws {
    let fixture = LocalControlEndpointFixture()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let dispatcher = ActionDispatcher(registry: LocalControlEndpointFixture.registry())
    var observedPostDispatches: [ActionRequest] = []
    let commandRoutingRuntime = CommandRoutingLaunchBootstrap.runtime(
      configuration: nil,
      registry: LocalControlEndpointFixture.registry(),
      dispatcher: dispatcher
    )
    let endpoint = fixture.endpoint(
      dispatcher: dispatcher,
      runAction: { request, context, confirmation in
        XCTAssertEqual(confirmation, .none)
        return CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
          request,
          context: context,
          runtime: commandRoutingRuntime,
          source: "local_control",
          tracing: ActionDispatchTraceContext(
            runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
          ),
          confirmAction: { _, _, _ in false },
          postDispatchObserver: { request, _ in observedPostDispatches.append(request) }
        )
      }
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "action.run", "action_id": "pane.focus"],
        requestID: "source-trace"
      )
    )

    XCTAssertTrue(response.ok)
    let dispatchTrace = try XCTUnwrap(
      lines.lines.first { $0.contains("\"name\":\"action.dispatch\"") })
    XCTAssertTrue(dispatchTrace.contains("\"action.source\":\"local_control\""))
    XCTAssertEqual(observedPostDispatches.map(\.id), ["pane.focus"])
  }

  func testConfirmationRequiredReturnsFailureWithoutRetry() throws {
    let fixture = LocalControlEndpointFixture()
    let handlerCalls = LocalControlEndpointCounter()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(
          id: "workspace_tab.close",
          fields: ["workspace_tab_id": ActionPayloadField(.string)],
          requiresConfirmation: true,
          handler: { _, _, _ in
            handlerCalls.increment()
            return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
          }
        )
      ]))
    let response = try fixture.response(
      from: fixture.endpoint(dispatcher: dispatcher),
      request: Self.request(
        address: fixture.validTabAddress(),
        intent: ["kind": "action.run", "action_id": "workspace_tab.close"]
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .confirmationRequired)
    XCTAssertEqual(handlerCalls.value, 0)
  }

  func testContextCurrentAndAddressedDispatchUseCanonicalTargets() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let context = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )
    XCTAssertTrue(context.ok)
    XCTAssertEqual(
      context.target?["workspace"], "workspace:workspace-two")
    XCTAssertEqual(
      context.target?["workspace_tab"], "tab:tab-two-b")
    XCTAssertEqual(context.target?["pane"], "pane:pane-two-b-1")
    XCTAssertNil(context.data?["targets"])

    let run = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address,
        intent: ["kind": "action.run", "action_id": "pane.focus"]
      )
    )
    XCTAssertTrue(run.ok)
    XCTAssertEqual(
      run.target?["workspace"], "workspace:workspace-two")
    XCTAssertNil(run.data?["targets"])
    XCTAssertEqual(fixture.workspaceStore.selectedWorkspaceID, "base")
    XCTAssertEqual(fixture.workspaceStore.selectedTabStore.selectedTabID, "tab-one-a")
  }

  func testContextCurrentReportsResolverDerivedLocalTerminalContext() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/provider-cwd",
        instanceID: "nvim-1",
        lastSeenAt: fixture.now,
        staleAfter: fixture.now.addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-two-b-1"
    )
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_id"], .string("pane-two-b-1"))
    XCTAssertEqual(resolved["pane_kind"], .string("terminal"))
    XCTAssertEqual(resolved["cwd_source"], .string("nvim_plugin"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(true))
    XCTAssertEqual(resolved["has_remote_cwd"], .bool(false))
    XCTAssertNil(resolved["provider_generation"])
    XCTAssertTrue(
      resolved["provider_statuses"]?.arrayValue?.contains {
        $0.objectValue?["kind"] == .string("nvim")
          && $0.objectValue?["status"] == .string("available")
      } == true
    )
    XCTAssertEqual(response.body?["keyboard_owner_pane"], .null)
    XCTAssertEqual(response.body?["focused_pane"], .null)
    XCTAssertEqual(
      response.body?["delivery_target_pane"]?.objectValue?["kind"], .string("terminal"))
  }

  func testContextCurrentUsesAsyncPreflightForAddressedTmuxTerminalContext() async throws {
    let fixture = LocalControlEndpointFixture()
    let address = fixture.validPaneAddress()
    let endpoint = fixture.endpoint(
      contextPreflight: { context in
        fixture.recordTmuxProvider(Self.freshTmuxProvider(cwd: "/fresh-tmux"), for: "pane-one-a-1")
        return fixture.refreshedContext(for: context)
      }
    )

    let response = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_id"], .string("pane-one-a-1"))
    XCTAssertEqual(resolved["cwd_source"], .string("tmux_active_pane"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(true))
    XCTAssertTrue(
      resolved["provider_statuses"]?.arrayValue?.contains {
        $0.objectValue?["kind"] == .string("tmux")
          && $0.objectValue?["status"] == .string("available")
      } == true
    )
  }

  func testContextCurrentFallsBackCleanlyWhenTmuxPreflightDegradesProvider() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      contextPreflight: { context in
        fixture.recordTmuxProvider(Self.degradedTmuxProvider(), for: "pane-one-a-1")
        return fixture.refreshedContext(for: context)
      }
    )

    let response = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(), intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertNotEqual(resolved["cwd_source"], .string("tmux_active_pane"))
    XCTAssertTrue(
      resolved["provider_statuses"]?.arrayValue?.contains {
        $0.objectValue?["kind"] == .string("tmux")
          && $0.objectValue?["status"] == .string("stale")
      } == true
    )
  }

  func testHelperOriginatedTmuxActionsRemainDisallowed() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(
        registry: try ActionRegistry(descriptors: [
          LocalControlEndpointFixture.descriptor(
            id: "tool.tmux.switch_window",
            fields: [
              "pane_id": ActionPayloadField(.string),
              "tmux_window_id": ActionPayloadField(.string),
            ]
          )
        ]))
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "action.run",
          "action_id": "tool.tmux.switch_window",
          "payload": [
            "pane_id": "pane-one-a-1",
            "tmux_window_id": "@5",
          ],
        ],
        requestID: "tmux-helper-action"
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

  func testNvimLifecycleRegisterUpdateHeartbeatAndUnregisterMutatesProviderState() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "buffers": ["/workspace/project/Sources/App.swift", "relative-secret"],
          "rpc_address": "/tmp/ibudo-nvim.sock",
          "capabilities": ["open_file_current_window"],
          "last_seen_at": "2001-01-01T00:16:40Z",
        ],
        requestID: "nvim-register"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertEqual(
      register.body?["context_generation"], .number(Double(fixture.identity.contextGeneration)))
    let registered = fixture.nvimProvider(for: paneID)
    XCTAssertEqual(registered.status, .available)
    XCTAssertEqual(registered.instanceID, "nvim-1")
    XCTAssertEqual(registered.workingDirectory, "/workspace/project")
    XCTAssertEqual(registered.currentFilePath, "/workspace/project/Sources/App.swift")
    XCTAssertEqual(registered.bufferFilePaths, ["/workspace/project/Sources/App.swift"])
    XCTAssertEqual(registered.rpcAddress, "/tmp/ibudo-nvim.sock")
    XCTAssertEqual(registered.staleAfter, fixture.now.addingTimeInterval(15).timeIntervalSince1970)

    let contextAfterRegister = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "context.current"],
        requestID: "context-after-register"
      )
    )
    let resolvedAfterRegister = try XCTUnwrap(
      contextAfterRegister.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolvedAfterRegister["cwd_source"], .string("nvim_plugin"))

    let updateGeneration = fixture.identity.contextGeneration
    let update = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.update",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/Updated.swift",
          "buffers": ["/workspace/project/Sources/Updated.swift"],
        ],
        requestID: "nvim-update"
      )
    )

    XCTAssertTrue(update.ok)
    XCTAssertGreaterThan(fixture.identity.contextGeneration, updateGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).currentFilePath,
      "/workspace/project/Sources/Updated.swift"
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let heartbeatGeneration = fixture.identity.contextGeneration
    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.heartbeat",
        payload: [
          "last_seen_at": "2001-01-01T00:17:10Z"
        ],
        requestID: "nvim-heartbeat"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, heartbeatGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).lastSeenAt,
      fixture.now
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let staleAddress = fixture.validPaneAddress()
    let unregister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-unregister"
      )
    )

    XCTAssertTrue(unregister.ok)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).status, .notRegistered)
  }

  func testNvimLifecycleDoesNotAllowHelperFreshnessBeyondFifteenSeconds() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "last_seen_at": "2001-01-01T00:16:40Z",
          "stale_after": 120,
        ],
        requestID: "nvim-register-long-freshness"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.heartbeat",
        payload: [
          "last_seen_at": "2001-01-01T00:17:10Z",
          "stale_after": 120,
        ],
        requestID: "nvim-heartbeat-long-freshness"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )
  }

  func testNvimLifecycleIgnoresFutureHelperLastSeenAtForRegisterAndUpdate() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "last_seen_at": "2001-01-01T00:17:10Z",
        ],
        requestID: "nvim-register-future-last-seen"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let update = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.update",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/Updated.swift",
          "last_seen_at": "2001-01-01T00:18:10Z",
        ],
        requestID: "nvim-update-future-last-seen"
      )
    )

    XCTAssertTrue(update.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).currentFilePath, "/workspace/project/Sources/Updated.swift")
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )
  }

  func testNvimHeartbeatIgnoresOldHelperLastSeenAtAndRefreshesProvider() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "last_seen_at": "2001-01-01T00:16:40Z",
          "stale_after": 30,
        ],
        requestID: "nvim-register-before-expired-heartbeat"
      )
    )
    XCTAssertTrue(register.ok)

    let providerBeforeHeartbeat = fixture.nvimProvider(for: paneID)
    let generationBeforeHeartbeat = fixture.identity.contextGeneration

    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.heartbeat",
        payload: [
          "last_seen_at": "2001-01-01T00:16:00Z",
          "stale_after": 1,
        ],
        requestID: "nvim-expired-heartbeat"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, generationBeforeHeartbeat)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).workingDirectory, providerBeforeHeartbeat.workingDirectory)

    let current = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "context.current"],
        requestID: "context-after-expired-heartbeat"
      )
    )
    let resolved = try XCTUnwrap(current.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["cwd_source"], .string("nvim_plugin"))
  }

  func testNvimRegistrationRejectionsDoNotMutateProviderState() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let originalGeneration = fixture.identity.contextGeneration

    let staleBoot = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: fixture.validPaneAddress().merging(["app_boot_id": "old-boot"]) { _, new in new },
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-stale-boot"
      )
    )
    XCTAssertFalse(staleBoot.ok)
    XCTAssertEqual(staleBoot.error?.diagnosticCode, "app_boot_id_mismatch")

    let wrongPane = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: fixture.validPaneAddress(pane: "pane:missing"),
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-wrong-pane"
      )
    )
    XCTAssertFalse(wrongPane.ok)
    XCTAssertEqual(wrongPane.error?.diagnosticCode, "pane_stale")

    let missingInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim"],
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-missing-instance"
      )
    )
    XCTAssertFalse(missingInstance.ok)
    XCTAssertEqual(missingInstance.error?.diagnosticCode, "nvim_instance_missing")

    let unsupportedSource = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tests", "instance_id": "nvim-1"],
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-unsupported-source"
      )
    )
    XCTAssertFalse(unsupportedSource.ok)
    XCTAssertEqual(unsupportedSource.error?.diagnosticCode, "unsupported_source_tool")

    fixture.replacePane(
      id: paneID,
      in: "tab-one-a",
      with: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
        fallbackTitle: "ssh prod"
      )
    )
    let sshPane = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-ssh-pane"
      )
    )
    XCTAssertFalse(sshPane.ok)
    XCTAssertEqual(sshPane.error?.diagnosticCode, "nvim_terminal_unavailable")

    XCTAssertEqual(fixture.nvimProvider(for: paneID).status, .notRegistered)
    XCTAssertEqual(fixture.identity.contextGeneration, originalGeneration + 1)
  }

  func testNvimInvalidCWDDoesNotContributeNvimPluginContext() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "relative/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "buffers": ["/workspace/project/Sources/App.swift", "../secret"],
        ],
        requestID: "nvim-invalid-cwd"
      )
    )

    XCTAssertTrue(register.ok)
    let provider = fixture.nvimProvider(for: "pane-one-a-1")
    XCTAssertNil(provider.workingDirectory)
    XCTAssertEqual(provider.currentFilePath, "/workspace/project/Sources/App.swift")
    XCTAssertEqual(provider.bufferFilePaths, ["/workspace/project/Sources/App.swift"])

    let current = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "context.current"],
        requestID: "context-after-invalid-cwd"
      )
    )
    let resolved = try XCTUnwrap(current.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertNotEqual(resolved["cwd_source"], .string("nvim_plugin"))
  }

  func testNvimLifecycleReportsDroppedInvalidCurrentFileAndBuffers() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "relative-file.swift",
          "buffers": ["/workspace/project/valid.swift", "../secret-buffer.swift"],
        ],
        requestID: "nvim-register-invalid-optional-context"
      )
    )

    XCTAssertTrue(register.ok)
    var provider = fixture.nvimProvider(for: "pane-one-a-1")
    XCTAssertNil(provider.currentFilePath)
    XCTAssertEqual(provider.bufferFilePaths, ["/workspace/project/valid.swift"])
    let registeredTrace = try XCTUnwrap(
      fixture.traceLines.lines.first {
        $0.contains("\"name\":\"terminal.context.nvim.registered\"")
      }
    )
    XCTAssertTrue(
      registeredTrace.contains("\"diagnostic.code\":\"nvim_invalid_current_file_dropped\""))
    XCTAssertTrue(registeredTrace.contains("\"diagnostic.code.1\":\"nvim_invalid_buffer_dropped\""))
    XCTAssertFalse(registeredTrace.contains("relative-file.swift"))
    XCTAssertFalse(registeredTrace.contains("secret-buffer.swift"))

    let update = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.update",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "still-relative.swift",
          "buffers": ["../secret-update.swift", "/workspace/project/updated.swift"],
        ],
        requestID: "nvim-update-invalid-optional-context"
      )
    )

    XCTAssertTrue(update.ok)
    provider = fixture.nvimProvider(for: "pane-one-a-1")
    XCTAssertNil(provider.currentFilePath)
    XCTAssertEqual(provider.bufferFilePaths, ["/workspace/project/updated.swift"])
    let updatedTrace = try XCTUnwrap(
      fixture.traceLines.lines.first {
        $0.contains("\"name\":\"terminal.context.nvim.updated\"")
      }
    )
    XCTAssertTrue(
      updatedTrace.contains("\"diagnostic.code\":\"nvim_invalid_current_file_dropped\""))
    XCTAssertTrue(updatedTrace.contains("\"diagnostic.code.1\":\"nvim_invalid_buffer_dropped\""))
    XCTAssertFalse(updatedTrace.contains("still-relative.swift"))
    XCTAssertFalse(updatedTrace.contains("secret-update.swift"))
  }

  func testNvimRegistrationRequiresCurrentContextGenerationButUnregisterDoesNot() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let staleAddress = fixture.validPaneAddress()

    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/workspace/project",
        instanceID: "nvim-1"
      ),
      for: "pane-one-a-1"
    )

    let staleRegister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-stale-register"
      )
    )
    XCTAssertFalse(staleRegister.ok)
    XCTAssertEqual(staleRegister.error?.diagnosticCode, "context_generation_mismatch")

    let staleUpdate = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.update",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-stale-update"
      )
    )
    XCTAssertFalse(staleUpdate.ok)
    XCTAssertEqual(staleUpdate.error?.diagnosticCode, "context_generation_mismatch")

    let unregister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-stale-unregister"
      )
    )
    XCTAssertTrue(unregister.ok)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1").status, .notRegistered)
  }

  func testNvimUnregisterInstanceMismatchDoesNotMutateProviderState() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/workspace/project",
        instanceID: "other-nvim"
      ),
      for: "pane-one-a-1"
    )
    let generation = fixture.identity.contextGeneration

    let unregister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-instance-mismatch"
      )
    )

    XCTAssertFalse(unregister.ok)
    XCTAssertEqual(unregister.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1").instanceID, "other-nvim")
    XCTAssertEqual(fixture.identity.contextGeneration, generation)
  }

  func testTmuxLifecycleRegisterUpdateHeartbeatAndUnregisterMutatesIdentityRegistryOnly() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register"
      )
    )

    XCTAssertTrue(register.ok)
    let registered = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(registered.workspaceTabID, "tab-one-a")
    XCTAssertEqual(registered.paneContentID, paneID)
    XCTAssertEqual(registered.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(registered.socketName, "default")
    XCTAssertEqual(registered.serverPID, 12345)
    XCTAssertEqual(registered.tmuxPaneID, "%3")
    XCTAssertEqual(registered.focusedTerminalProofSource, "tty")
    XCTAssertEqual(registered.focusedTerminalProofValue, "/dev/ttys001")
    XCTAssertEqual(registered.observedAt, fixture.now)
    XCTAssertEqual(fixture.tmuxProvider(for: paneID).status, .notRegistered)

    let update = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.update",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%4",
          "tty": "/dev/ttys002",
        ],
        requestID: "tmux-update"
      )
    )

    XCTAssertTrue(update.ok)
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.tmuxPaneID, "%4")
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.focusedTerminalProofValue, "/dev/ttys002")

    let heartbeatGeneration = fixture.identity.contextGeneration
    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-heartbeat"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, heartbeatGeneration)
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.observedAt, fixture.now)

    let unregister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.unregister",
        requestID: "tmux-unregister"
      )
    )

    XCTAssertTrue(unregister.ok)
    XCTAssertNil(fixture.tmuxIdentityHint(for: paneID))
  }

  func testTmuxLifecycleExplicitPayloadRecordsIdentityHintWithoutProviderCwd() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "socket_path": "/private/tmp/tmux-501/default",
          "server_pid": 12345,
          "tmux_pane": "%3",
          "client_name": "client-1",
          "client_tty": "/dev/ttys001",
          "pane_tty": "/dev/ttys009",
        ],
        requestID: "tmux-explicit-register"
      )
    )

    XCTAssertTrue(register.ok)
    let registered = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(registered.workspaceTabID, "tab-one-a")
    XCTAssertEqual(registered.paneContentID, paneID)
    XCTAssertEqual(registered.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(registered.socketName, "default")
    XCTAssertEqual(registered.serverPID, 12345)
    XCTAssertEqual(registered.tmuxPaneID, "%3")
    XCTAssertEqual(registered.focusedTerminalProofSource, "pane_tty")
    XCTAssertEqual(registered.focusedTerminalProofValue, "/dev/ttys009")
    XCTAssertEqual(registered.observedAt, fixture.now)
    let provider = fixture.tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .notRegistered)
    XCTAssertNil(provider.activePaneCWD)
  }

  func testTmuxLifecycleAcceptsRepeatedSameInstanceRegisterAndUpdate() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let payload: [String: Any] = [
      "tmux": "/private/tmp/tmux-501/default,12345,0",
      "tmux_pane": "%3",
      "tty": "/dev/ttys001",
    ]

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-register"
      )
    )
    let repeatedRegister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-register-repeat"
      )
    )
    let repeatedUpdate = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.update",
        payload: payload,
        requestID: "tmux-update-repeat"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertTrue(repeatedRegister.ok)
    XCTAssertTrue(repeatedUpdate.ok)
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.tmuxPaneID, "%3")
  }

  func testTmuxLifecycleRejectsWrongInstanceRegisterWithoutMutatingIdentity() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let initialInstanceID = "tmux-1421909ec6a782a755e522265332fbf6c1c6fc56b27ae0d123dac4ff149de196"
    let changedInstanceID = "tmux-3d6493578dd6db69cc528597b57e10da7dad792526b1eb8259ed92b796e09739"
    let initialPayload: [String: Any] = [
      "tmux": "/private/tmp/tmux-501/default,12345,0",
      "tmux_pane": "%3",
      "tty": "/dev/ttys001",
    ]
    let wrongInstancePayload: [String: Any] = [
      "tmux": "/private/tmp/tmux-501/other,54321,0",
      "tmux_pane": "%9",
      "tty": "/dev/ttys009",
    ]

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.register",
        payload: initialPayload,
        requestID: "tmux-register"
      )
    )
    let wrongRegister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": changedInstanceID],
        kind: "tool_context.tmux.register",
        payload: wrongInstancePayload,
        requestID: "tmux-register-wrong-instance"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertFalse(wrongRegister.ok)
    XCTAssertEqual(wrongRegister.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.registered""#)
          && $0.contains(#""request.id":"tmux-register-wrong-instance""#)
          && $0.contains(#""diagnostic.code":"tmux_instance_mismatch""#)
      }
    )
    let identity = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(identity.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(identity.tmuxPaneID, "%3")
    XCTAssertEqual(identity.focusedTerminalProofValue, "/dev/ttys001")
  }

  func testTmuxUpdateReplacesPaneIdentityForChangedHelperInstance() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let initialInstanceID = "tmux-1421909ec6a782a755e522265332fbf6c1c6fc56b27ae0d123dac4ff149de196"
    let changedInstanceID = "tmux-3d6493578dd6db69cc528597b57e10da7dad792526b1eb8259ed92b796e09739"

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register-before-changed-instance-update"
      )
    )
    XCTAssertTrue(register.ok)

    let update = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": changedInstanceID],
        kind: "tool_context.tmux.update",
        payload: [
          "tmux": "/private/tmp/tmux-501/other,54321,0",
          "tmux_pane": "%9",
          "tty": "/dev/ttys009",
        ],
        requestID: "tmux-update-changed-instance"
      )
    )

    XCTAssertTrue(update.ok)
    let updated = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(updated.socketPath, "/private/tmp/tmux-501/other")
    XCTAssertEqual(updated.tmuxPaneID, "%9")
    XCTAssertEqual(updated.focusedTerminalProofValue, "/dev/ttys009")

    let staleHeartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-stale-heartbeat-after-changed-instance-update"
      )
    )
    XCTAssertFalse(staleHeartbeat.ok)
    XCTAssertEqual(staleHeartbeat.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.heartbeat""#)
          && $0.contains(#""request.id":"tmux-stale-heartbeat-after-changed-instance-update""#)
          && $0.contains(#""diagnostic.code":"tmux_instance_mismatch""#)
      }
    )

    let staleUnregister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.unregister",
        requestID: "tmux-stale-unregister-after-changed-instance-update"
      )
    )
    XCTAssertFalse(staleUnregister.ok)
    XCTAssertEqual(staleUnregister.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.unregistered""#)
          && $0.contains(#""request.id":"tmux-stale-unregister-after-changed-instance-update""#)
          && $0.contains(#""diagnostic.code":"tmux_instance_mismatch""#)
      }
    )
    XCTAssertNotNil(fixture.tmuxIdentityHint(for: paneID))

    let freshHeartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": changedInstanceID],
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-fresh-heartbeat-after-changed-instance-update"
      )
    )
    XCTAssertTrue(freshHeartbeat.ok)
  }

  func testTmuxUpdateReplacesPaneIdentityForSameHelperInstance() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register-before-update"
      )
    )
    XCTAssertTrue(register.ok)

    let update = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.update",
        payload: [
          "tmux": "/private/tmp/tmux-501/other,54321,0",
          "tmux_pane": "%9",
          "tty": "/dev/ttys009",
        ],
        requestID: "tmux-update-same-instance"
      )
    )

    XCTAssertTrue(update.ok)
    let updated = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(updated.socketPath, "/private/tmp/tmux-501/other")
    XCTAssertEqual(updated.tmuxPaneID, "%9")
    XCTAssertEqual(updated.focusedTerminalProofSource, "tty")
    XCTAssertEqual(updated.focusedTerminalProofValue, "/dev/ttys009")

    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-heartbeat-after-update"
      )
    )
    XCTAssertTrue(heartbeat.ok)
  }

  func testTmuxLifecycleRejectsWrongInstanceAndNonLocalTerminalTargets() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register-before-mismatch"
      )
    )
    XCTAssertTrue(register.ok)

    let mismatchedHeartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": "other-tmux"],
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-heartbeat-mismatch"
      )
    )
    XCTAssertFalse(mismatchedHeartbeat.ok)
    XCTAssertEqual(mismatchedHeartbeat.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertNotNil(fixture.tmuxIdentityHint(for: paneID))

    fixture.replacePane(
      id: paneID,
      in: "tab-one-a",
      with: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
        fallbackTitle: "ssh prod"
      )
    )
    let sshPane = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-ssh-pane"
      )
    )
    XCTAssertFalse(sshPane.ok)
    XCTAssertEqual(sshPane.error?.diagnosticCode, "tmux_terminal_unavailable")
  }

  func testTmuxLifecycleRejectsMalformedTmuxEnvironmentWithoutMutatingIdentity() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let malformed = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0,extra",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-malformed-extra-field"
      )
    )

    XCTAssertFalse(malformed.ok)
    XCTAssertEqual(malformed.error?.diagnosticCode, "tmux_identity_malformed")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.registered""#)
          && $0.contains(#""request.id":"tmux-malformed-extra-field""#)
          && $0.contains(#""diagnostic.code":"tmux_identity_malformed""#)
      }
    )
    XCTAssertNil(fixture.tmuxIdentityHint(for: paneID))

    let malformedSession = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,garbage",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-malformed-session-field"
      )
    )

    XCTAssertFalse(malformedSession.ok)
    XCTAssertEqual(malformedSession.error?.diagnosticCode, "tmux_identity_malformed")
    XCTAssertNil(fixture.tmuxIdentityHint(for: paneID))
  }

  func testNvimOpenFileInIbudoHelperEnvelopeDispatchesForTrustedMatchingInstance() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var dispatchedRequests: [ActionRequest] = []
    var dispatchedPaneIDs: [PaneContentID?] = []
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { request, context, confirmation in
        XCTAssertEqual(confirmation, .none)
        dispatchedRequests.append(request)
        dispatchedPaneIDs.append(context.deliveryTargetPane?.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-accepted"
      )
    )

    XCTAssertTrue(response.ok)
    XCTAssertEqual(
      response.body?["receipt"]?.objectValue?["action_id"], .string("tool.nvim.open_file_in_ibudo"))
    XCTAssertEqual(response.target?["workspace"], "workspace:base")
    XCTAssertEqual(response.target?["workspace_tab"], "tab:tab-one-a")
    XCTAssertEqual(response.target?["pane"], "pane:pane-one-a-1")
    XCTAssertEqual(dispatchedRequests.map(\.id), ["tool.nvim.open_file_in_ibudo"])
    XCTAssertEqual(
      dispatchedRequests.first?.payload["path"], .string("/workspace/project/Sources/App.swift"))
    XCTAssertEqual(dispatchedPaneIDs, ["pane-one-a-1"])
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testNvimOpenFileInIbudoHelperEnvelopeRejectsStaleContextGenerationWithoutDispatch()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var didDispatch = false
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { _, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
      }
    )
    var staleAddress = fixture.validPaneAddress()
    staleAddress["context_generation"] = fixture.identity.contextGeneration - 1

    let response = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        address: staleAddress,
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-stale-generation"
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .staleRequest)
    XCTAssertEqual(response.error?.diagnosticCode, "context_generation_mismatch")
    XCTAssertFalse(didDispatch)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testNvimOpenFileInIbudoHelperEnvelopeRejectsMissingAndMismatchedSourceInstance()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var didDispatch = false
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { _, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
      }
    )

    let missingInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim"],
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-missing-instance"
      )
    )
    let mismatchedInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "other-nvim"],
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-wrong-instance"
      )
    )

    XCTAssertFalse(missingInstance.ok)
    XCTAssertEqual(missingInstance.error?.code, .unauthorizedSource)
    XCTAssertEqual(missingInstance.error?.diagnosticCode, "nvim_instance_missing")
    XCTAssertFalse(mismatchedInstance.ok)
    XCTAssertEqual(mismatchedInstance.error?.code, .staleRequest)
    XCTAssertEqual(mismatchedInstance.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertFalse(didDispatch)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testNvimOpenFileHelperEnvelopeRejectsMissingAndMismatchedSourceInstance()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var didDispatch = false
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { _, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
      }
    )

    let missingInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim"],
        actionID: "tool.nvim.open_file",
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-file-missing-instance"
      )
    )
    let mismatchedInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "other-nvim"],
        actionID: "tool.nvim.open_file",
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-file-wrong-instance"
      )
    )

    XCTAssertFalse(missingInstance.ok)
    XCTAssertEqual(missingInstance.error?.code, .unauthorizedSource)
    XCTAssertEqual(missingInstance.error?.diagnosticCode, "nvim_instance_missing")
    XCTAssertFalse(mismatchedInstance.ok)
    XCTAssertEqual(mismatchedInstance.error?.code, .staleRequest)
    XCTAssertEqual(mismatchedInstance.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertFalse(didDispatch)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testContextCurrentReportsAddressedSSHRemoteContextWithoutLocalCWD() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.replacePane(
      id: "pane-two-b-1",
      in: "tab-two-b",
      with: PaneContentRecord(
        id: "pane-two-b-1",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(
          hostIntent: SSHHostIntent(rawHost: "prod"),
          reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
        ),
        fallbackTitle: "ssh prod"
      )
    )
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_kind"], .string("sshTerminal"))
    XCTAssertEqual(resolved["cwd_source"], .string("ssh_remote"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(false))
    XCTAssertEqual(resolved["has_remote_cwd"], .bool(true))
    XCTAssertEqual(resolved["provider_statuses"]?.arrayValue?.count, 5)
  }

  func testProviderMutationMakesFreshnessAddressStale() throws {
    let fixture = LocalControlEndpointFixture()
    let address = fixture.address(
      workspace: "workspace:base",
      workspaceTab: "tab:tab-one-a",
      pane: "pane:pane-one-a-1",
      originWorkspace: "workspace:base",
      originWorkspaceTab: "tab:tab-one-a",
      originPane: "pane:pane-one-a-1",
      appBootID: fixture.identity.appBootID,
      contextGeneration: fixture.identity.contextGeneration
    )
    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: "/provider-cwd"),
      for: "pane-one-a-1"
    )

    let result = fixture.bridge().normalizedAction(
      requestID: "stale-provider-context",
      address: address,
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testLiveEndpointSocketRoutesPaneFocusThroughEndpoint() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let fixture = LocalControlEndpointFixture()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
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
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: LocalControlActionAllowlist.allowedEndpointIntents.map(\.rawValue),
      actions: LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue)
    )
    defer { endpoint.stop() }
    let record = try XCTUnwrap(store.readDiscoveryRecord())

    let response = try await LocalControlSocketServer.sendOneRequest(
      to: record.socketPath,
      request: try JSONSerialization.data(
        withJSONObject: Self.request(
          address: fixture.validPaneAddress(),
          intent: ["kind": "action.run", "action_id": "pane.focus"],
          requestID: "socket-focus"
        )
      )
    )

    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.target?["pane"], "pane:pane-one-a-1")
  }

  func testTracesRecordBoundedFieldsAndOmitPayloadContent() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "action.run",
          "action_id": "pane.rename",
          "payload": ["title": "secret terminal buffer content"],
        ],
        requestID: "trace-request"
      )
    )

    XCTAssertTrue(response.ok)
    let line = try XCTUnwrap(fixture.traceLines.lines.last)
    XCTAssertTrue(line.contains("\"request.id\":\"trace-request\""))
    XCTAssertTrue(line.contains("\"source.tool\":\"tests\""))
    XCTAssertTrue(line.contains("\"intent.kind\":\"action.run\""))
    XCTAssertTrue(line.contains("\"action.id\":\"pane.rename\""))
    XCTAssertTrue(line.contains("\"target.pane\":\"pane:pane-one-a-1\""))
    XCTAssertFalse(line.contains("secret terminal buffer content"))
  }

  func testCanonicalHandleResolutionBuildsAddressedContext() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "request-1",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:workspace-two",
        workspaceTab: "tab:tab-two-b",
        pane: "pane:pane-two-b-1",
        originWorkspace: "workspace:workspace-two",
        originWorkspaceTab: "tab:tab-two-b",
        originPane: "pane:pane-two-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-two-b"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-two-b-1"))
    XCTAssertEqual(result.target.workspaceID, "workspace-two")
    XCTAssertEqual(result.target.workspaceTabID, "tab-two-b")
    XCTAssertEqual(result.target.paneID, "pane-two-b-1")
    XCTAssertEqual(result.context.workspace?.id, "workspace-two")
    XCTAssertEqual(result.context.workspaceTab?.id, "tab-two-b")
    XCTAssertNil(result.context.keyboardOwnerPane)
    XCTAssertEqual(result.context.deliveryTargetPane?.id, "pane-two-b-1")
    XCTAssertEqual(fixture.workspaceStore.selectedWorkspaceID, "base")
    XCTAssertEqual(fixture.workspaceStore.selectedTabStore.selectedTabID, "tab-one-a")
  }

  func testSelectorResolutionWithinResolvedOwners() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "request-2",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:#2",
        workspaceTab: "tab:#2",
        pane: "pane:#1",
        originWorkspace: "workspace:workspace-two",
        originWorkspaceTab: "tab:tab-two-b",
        originPane: "pane:pane-two-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.workspaceID, "workspace-two")
    XCTAssertEqual(result.target.workspaceTabID, "tab-two-b")
    XCTAssertEqual(result.target.paneID, "pane-two-b-1")
    XCTAssertEqual(result.target.canonicalTargetHandles["workspace"], "workspace:workspace-two")
    XCTAssertEqual(result.target.canonicalTargetHandles["workspace_tab"], "tab:tab-two-b")
    XCTAssertEqual(result.target.canonicalTargetHandles["pane"], "pane:pane-two-b-1")
  }

  func testMissingSelectorTargetReturnsPreDispatchFailure() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-3",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:#99",
        workspaceTab: nil,
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .targetNotFound)
    XCTAssertEqual(result.failure?.diagnosticCode, "workspace_not_found")
  }

  func testExplicitMissingHandlesReturnStaleTarget() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let missingWorkspace = bridge.normalizedAction(
      requestID: "missing-workspace-handle",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:missing",
        workspaceTab: nil,
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )
    XCTAssertEqual(missingWorkspace.failure?.code, .staleTarget)
    XCTAssertEqual(missingWorkspace.failure?.diagnosticCode, "workspace_stale")

    let missingTab = bridge.normalizedAction(
      requestID: "missing-tab-handle",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:missing",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )
    XCTAssertEqual(missingTab.failure?.code, .staleTarget)
    XCTAssertEqual(missingTab.failure?.diagnosticCode, "workspace_tab_stale")

    let missingPane = bridge.normalizedAction(
      requestID: "missing-pane-handle",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:missing",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )
    XCTAssertEqual(missingPane.failure?.code, .staleTarget)
    XCTAssertEqual(missingPane.failure?.diagnosticCode, "pane_stale")
  }

  func testSelectorNoMatchRemainsTargetNotFound() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "missing-tab-selector",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:#99",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .targetNotFound)
    XCTAssertEqual(result.failure?.diagnosticCode, "workspace_tab_not_found")
  }

  func testUnknownAndExcludedActionsRejectBeforeTargetAndFreshnessResolution() throws {
    let fixture = LocalControlEndpointFixture()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(id: "pane.clear_title", fields: [:])
      ]))
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: fixture.workspaceStore,
        identity: fixture.identity
      ),
      dispatcher: dispatcher
    )
    let missingFreshnessAndTarget = fixture.address(
      window: "window:main",
      workspace: "workspace:missing",
      workspaceTab: "tab:missing",
      pane: "pane:missing"
    )

    let unknown = bridge.normalizedAction(
      requestID: "unknown-before-target",
      address: missingFreshnessAndTarget,
      kind: .run,
      request: ActionRequest(id: "unknown.action")
    )
    XCTAssertEqual(unknown.failure?.code, .unknownAction)
    XCTAssertEqual(unknown.failure?.diagnosticCode, "unknown_action")

    let excluded = bridge.normalizedAction(
      requestID: "excluded-before-target",
      address: missingFreshnessAndTarget,
      kind: .run,
      request: ActionRequest(id: "pane.clear_title")
    )
    XCTAssertEqual(excluded.failure?.code, .actionUnavailable)
    XCTAssertEqual(excluded.failure?.diagnosticCode, "action_not_allowlisted")
  }

  func testStaleRequestFailsBeforeDispatch() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration - 1
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testCanonicalFreshnessFieldsSatisfyOriginIdentity() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "canonical-freshness",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.workspaceID, "base")
    XCTAssertEqual(result.target.workspaceTabID, "tab-one-a")
    XCTAssertEqual(result.target.paneID, "pane-one-a-1")
  }

  func testFocusedHelperOriginCanTargetDifferentExplicitPane() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "cross-pane-target",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.workspaceTabID, "tab-one-b")
    XCTAssertEqual(result.target.paneID, "pane-one-b-1")
    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-b"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-one-b-1"))
  }

  func testMissingFreshnessFieldsFailAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4b",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1"
      ),
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_app_boot_id")
  }

  func testMissingOriginWorkspaceFreshnessFailsAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4c",
      address: fixture.address(
        window: "window:main",
        workspace: nil,
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_workspace")
  }

  func testTargetSelectorsDoNotSatisfyOriginFreshness() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4c-selector",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:active",
        workspaceTab: "tab:active",
        pane: "pane:focused",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_workspace")
  }

  func testMissingOriginTabFreshnessFailsAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4d",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: nil,
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_workspace_tab")
  }

  func testMissingOriginPaneFreshnessFailsAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4e",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_pane")
  }

  func testDuplicateDisplayIndexSelectorReturnsAmbiguousTarget() {
    let fixture = LocalControlEndpointFixture(duplicateBaseTabDisplayIndex: true)
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "duplicate-tab-index",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:#1",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .ambiguousTarget)
    XCTAssertEqual(result.failure?.diagnosticCode, "workspace_tab_selector_ambiguous")
  }

  func testMismatchedOriginWorkspaceFreshnessFailsAsStaleRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4f",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:workspace-two",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_workspace_tab_mismatch")
  }

  func testMismatchedOriginTabFreshnessFailsAsStaleRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4g",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_pane_mismatch")
  }

  func testMismatchedOriginPaneFreshnessFailsAsStaleRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4h",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_pane_mismatch")
  }

  func testPayloadTargetMismatchFailsBeforeDispatch() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-5",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.focus",
        payload: ["pane_id": .string("pane-two-a-1")]
      )
    )

    XCTAssertEqual(result.failure?.code, .invalidPayload)
    XCTAssertEqual(result.failure?.diagnosticCode, "target_payload_mismatch")
  }

  func testRegisteredNonAllowlistedActionRejectsBeforePayloadNormalization() {
    let fixture = LocalControlEndpointFixture()
    let dispatcher = ActionDispatcher(
      registry: try! ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(
          id: "git.open",
          fields: ["path": ActionPayloadField(.string)]
        )
      ]))
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: fixture.workspaceStore,
        identity: fixture.identity
      ),
      dispatcher: dispatcher
    )

    let response = bridge.dispatch(
      requestID: "non-allowlisted-bad-payload",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "git.open")
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .actionUnavailable)
    XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

  func testPaneTargetActionDefaultsOmittedPaneToFocusedPane() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "default-focused-pane",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.paneID, "pane-one-a-1")
    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-a"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-one-a-1"))
  }

  func testDirectionalFocusAcceptsFocusedOrigin() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-6",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus_right")
    )

    XCTAssertNil(result.failure)
    XCTAssertEqual(try? result.get().request.payload["pane_id"], .string("pane-one-a-1"))
  }

  func testDirectionalFocusRejectsExplicitUnfocusedOriginWithoutRecentObservation() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "unfocused-origin-no-observation",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus_right")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_focus_mismatch")
  }

  func testDirectionalFocusAcceptsRecentMatchingOrigin() {
    let fixture = LocalControlEndpointFixture()
    fixture.identity.recordFocusObservation(
      paneID: "pane-one-b-1",
      workspaceTabID: "tab-one-b",
      workspaceID: "base",
      at: fixture.now.addingTimeInterval(-1)
    )
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-7",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus_right")
    )

    XCTAssertNil(result.failure)
  }

  func testDirectionalFocusRejectsOldOrigin() {
    let fixture = LocalControlEndpointFixture()
    fixture.identity.recordFocusObservation(
      paneID: "pane-one-b-1",
      workspaceTabID: "tab-one-b",
      workspaceID: "base",
      at: fixture.now.addingTimeInterval(-3)
    )
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-8",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus_right")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_focus_stale")
  }

  func testDirectionalFocusRejectsMismatchedOrigin() {
    let fixture = LocalControlEndpointFixture()
    fixture.identity.recordFocusObservation(
      paneID: "pane-two-a-1",
      workspaceTabID: "tab-two-a",
      workspaceID: "workspace-two",
      at: fixture.now.addingTimeInterval(-1)
    )
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-9",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus_right")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_focus_mismatch")
  }

  func testRejectedHelperDirectionalFocusRequestsDoNotDispatchOrMutateState() throws {
    let actionIDs: [ActionID] = [
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
    ]
    let cases:
      [(
        requestID: String,
        source: [String: Any],
        unsupportedTools: Set<String>,
        address: (LocalControlEndpointFixture) -> [String: Any],
        payload: [String: Any]?,
        expectedCode: LocalControlErrorCode,
        expectedDiagnosticCode: String
      )] = [
        (
          "helper-focus-stale-boot",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["app_boot_id": "old-boot"]) { _, new in new }
          },
          nil,
          .staleRequest,
          "app_boot_id_mismatch"
        ),
        (
          "helper-focus-stale-generation",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging([
              "window": "window:main",
              "context_generation": 0,
            ]) { _, new in new }
          },
          nil,
          .staleRequest,
          "context_generation_mismatch"
        ),
        (
          "helper-focus-invalid-window",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["window": "window:stale"]) { _, new in new }
          },
          nil,
          .targetNotFound,
          "window_not_found"
        ),
        (
          "helper-focus-unsupported-tool",
          ["kind": "helper", "tool": "old-helper", "instance_id": "helper-1"],
          ["old-helper"],
          { fixture in fixture.validPaneAddress() },
          nil,
          .unsupportedSource,
          "unsupported_source_tool"
        ),
        (
          "helper-focus-origin-workspace-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["origin_workspace": "workspace:workspace-two"]) {
              _, new in new
            }
          },
          nil,
          .staleRequest,
          "origin_workspace_tab_mismatch"
        ),
        (
          "helper-focus-origin-tab-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["origin_workspace_tab": "tab:tab-one-b"]) {
              _, new in new
            }
          },
          nil,
          .staleRequest,
          "origin_pane_mismatch"
        ),
        (
          "helper-focus-origin-pane-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["origin_pane": "pane:pane-one-b-1"]) { _, new in
              new
            }
          },
          nil,
          .staleRequest,
          "origin_pane_mismatch"
        ),
        (
          "helper-focus-missing-pane-selector",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["pane": "pane:#99"]) { _, new in new }
          },
          nil,
          .targetNotFound,
          "pane_not_found"
        ),
        (
          "helper-focus-stale-pane",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["pane": "pane:missing"]) { _, new in new }
          },
          nil,
          .staleTarget,
          "pane_stale"
        ),
        (
          "helper-focus-payload-pane-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in fixture.validPaneAddress() },
          ["pane_id": "pane-two-a-1"],
          .invalidPayload,
          "target_payload_mismatch"
        ),
      ]

    for actionID in actionIDs {
      for testCase in cases {
        let fixture = LocalControlEndpointFixture()
        fixture.recordNvimProvider(
          Self.freshNvimProvider(cwd: "/workspace/project"),
          for: "pane-one-a-1"
        )
        let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
        let selectedTabBefore = fixture.workspaceStore.selectedTabStore.selectedTabID
        let focusedPaneBefore =
          fixture.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID
        var dispatchCount = 0
        let endpoint = fixture.endpoint(
          runAction: { request, _, _ in
            dispatchCount += 1
            fixture.workspaceStore.selectedTabStore.selectTab("tab-one-b")
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          },
          sourcePolicy: LocalControlSourcePolicy(unsupportedTools: testCase.unsupportedTools)
        )
        let requestID = "\(testCase.requestID)-\(actionID.rawValue)"

        let response = try fixture.response(
          from: endpoint,
          request: Self.request(
            source: testCase.source,
            address: testCase.address(fixture),
            intent: [
              "kind": "action.run",
              "action_id": actionID.rawValue,
              "payload": testCase.payload ?? [:],
            ],
            requestID: requestID
          )
        )

        XCTAssertFalse(response.ok, requestID)
        XCTAssertEqual(response.error?.code, testCase.expectedCode, requestID)
        XCTAssertEqual(
          response.error?.diagnosticCode,
          testCase.expectedDiagnosticCode,
          requestID
        )
        XCTAssertEqual(dispatchCount, 0, requestID)
        XCTAssertEqual(fixture.workspaceStore.selectedTabStore.selectedTabID, selectedTabBefore)
        XCTAssertEqual(
          fixture.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID,
          focusedPaneBefore
        )
        XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
      }
    }
  }

  func testNonAllowlistedEdgeDelegationRejectsBeforeDispatch() {
    let fixture = LocalControlEndpointFixture()
    fixture.identity.recordFocusObservation(
      paneID: "pane-one-b-1",
      workspaceTabID: "tab-one-b",
      workspaceID: "base",
      at: fixture.now.addingTimeInterval(-1)
    )
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-10",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "target_slot_id": .string("slot-delegate"),
          "edge": .string("right"),
        ]
      )
    )

    XCTAssertEqual(result.failure?.code, .actionUnavailable)
    XCTAssertEqual(result.failure?.diagnosticCode, "action_not_allowlisted")

    let response = bridge.dispatch(
      requestID: "request-10",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "target_slot_id": .string("slot-delegate"),
          "edge": .string("right"),
        ]
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .actionUnavailable)
    XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

  func testPaneRenameStillRequiresTitlePayload() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-11",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.rename")
    )

    XCTAssertEqual(result.failure?.code, .invalidPayload)
    XCTAssertEqual(result.failure?.diagnosticCode, "invalid_payload")
  }

  func testWorkspaceTabGotoStillRequiresIndexPayload() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-12",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "workspace_tab.goto")
    )

    XCTAssertEqual(result.failure?.code, .invalidPayload)
    XCTAssertEqual(result.failure?.diagnosticCode, "invalid_payload")
  }

  func testWorkspaceTabSelectRequiresTabFreshnessButNotOriginPane() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "request-12b",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .availability,
      request: ActionRequest(id: "workspace_tab.select")
    ).get()

    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-b"))
    XCTAssertNil(result.request.payload["pane_id"])
  }

  func testSlotHandleIsRejectedAsActionTarget() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-13",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "slot:slot-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidSelector)
    XCTAssertEqual(result.failure?.diagnosticCode, "slot_not_action_target")
  }
}

extension LocalControlEndpointTests {
  fileprivate static func request(
    protocolName: String = "ibudo-control",
    source: [String: Any] = ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
    address: [String: Any]? = nil,
    intent: [String: Any],
    requestID: String = "request-1"
  ) -> [String: Any] {
    var envelope: [String: Any] = [
      "protocol": protocolName,
      "schema_version": 1,
      "request_id": requestID,
      "source": source,
      "intent": intent,
    ]
    if let address {
      envelope["address"] = address
    }
    return envelope
  }

  fileprivate static func nvimRequest(
    fixture: LocalControlEndpointFixture,
    source: [String: Any] = ["kind": "helper", "tool": "nvim", "instance_id": "nvim-1"],
    address: [String: Any]? = nil,
    kind: String,
    payload: [String: Any]? = nil,
    requestID: String
  ) -> [String: Any] {
    var intent: [String: Any] = ["kind": kind]
    if let payload {
      intent["payload"] = payload
    }
    return request(
      source: source,
      address: address ?? fixture.validPaneAddress(),
      intent: intent,
      requestID: requestID
    )
  }

  fileprivate static func tmuxRequest(
    fixture: LocalControlEndpointFixture,
    source: [String: Any] = ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
    address: [String: Any]? = nil,
    kind: String,
    payload: [String: Any]? = nil,
    requestID: String
  ) -> [String: Any] {
    var intent: [String: Any] = ["kind": kind]
    if let payload {
      intent["payload"] = payload
    }
    return request(
      source: source,
      address: address ?? fixture.validPaneAddress(),
      intent: intent,
      requestID: requestID
    )
  }

  fileprivate static func nvimActionRequest(
    fixture: LocalControlEndpointFixture,
    source: [String: Any] = ["kind": "helper", "tool": "nvim", "instance_id": "nvim-1"],
    address: [String: Any]? = nil,
    actionID: String = "tool.nvim.open_file_in_ibudo",
    path: String,
    sourceLabel: String? = nil,
    requestID: String
  ) -> [String: Any] {
    var payload: [String: Any] = ["path": path]
    if let sourceLabel {
      payload["source_label"] = sourceLabel
    }
    return request(
      source: source,
      address: address ?? fixture.validPaneAddress(),
      intent: [
        "kind": "action.run",
        "action_id": actionID,
        "payload": payload,
      ],
      requestID: requestID
    )
  }

  fileprivate static func freshNvimProvider(cwd: String) -> NvimTerminalContextProviderSnapshot {
    NvimTerminalContextProviderSnapshot(
      status: .available,
      workingDirectory: cwd,
      instanceID: "nvim-1",
      lastSeenAt: Date(timeIntervalSinceReferenceDate: 1_000),
      staleAfter: Date(timeIntervalSinceReferenceDate: 1_030).timeIntervalSince1970
    )
  }

  fileprivate static func freshTmuxProvider(cwd: String) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: "/private/tmp/tmux-501/default",
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      activePaneCWD: cwd,
      lastSeenAt: Date(timeIntervalSinceReferenceDate: 1_000),
      staleAfter: Date(timeIntervalSinceReferenceDate: 1_030).timeIntervalSince1970,
      capabilities: [.reportActivePane, .reportLocalCWD]
    )
  }

  fileprivate static func degradedTmuxProvider() -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .stale,
      socketPath: "/private/tmp/tmux-501/default",
      toolContext: TerminalToolContextSnapshot(
        providerKind: .tmux,
        displayDetails: ["tmux_timeout"]
      ),
      unavailableReasons: [.staleContext]
    )
  }

  fileprivate static func nvimPreviewActionRegistry() -> ActionRegistry {
    try! ActionRegistry(descriptors: [
      LocalControlEndpointFixture.descriptor(
        id: "tool.nvim.open_file",
        fields: [
          "path": ActionPayloadField(.string),
          "mode": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      LocalControlEndpointFixture.descriptor(
        id: "tool.nvim.open_file_in_ibudo",
        fields: [
          "path": ActionPayloadField(.string),
          "source_label": ActionPayloadField(.string, required: false),
        ]),
    ])
  }

  fileprivate static func appPingRequest(requestID: String = "ping-1") throws -> Data {
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": requestID,
      "source": ["kind": "helper", "tool": "tests"],
      "intent": ["kind": "app.ping"],
    ]
    return try JSONSerialization.data(withJSONObject: envelope)
  }

  fileprivate static func rawAddress(
    workspace: WorkspaceID,
    tab: WorkspaceTabID,
    pane: PaneContentID?,
    appBootID: String,
    contextGeneration: Int
  ) -> [String: Any] {
    var rawAddress: [String: Any] = [
      "window": "window:main",
      "workspace": "workspace:\(workspace.rawValue)",
      "workspace_tab": "tab:\(tab.rawValue)",
      "origin_workspace": "workspace:\(workspace.rawValue)",
      "origin_workspace_tab": "tab:\(tab.rawValue)",
      "app_boot_id": appBootID,
      "context_generation": contextGeneration,
    ]
    if let pane {
      rawAddress["pane"] = "pane:\(pane.rawValue)"
      rawAddress["origin_pane"] = "pane:\(pane.rawValue)"
    }
    return rawAddress
  }

  fileprivate static func address(
    workspace: WorkspaceID,
    tab: WorkspaceTabID,
    pane: PaneContentID?,
    appBootID: String,
    contextGeneration: Int
  ) throws -> LocalControlAddress {
    let rawAddress = rawAddress(
      workspace: workspace,
      tab: tab,
      pane: pane,
      appBootID: appBootID,
      contextGeneration: contextGeneration
    )
    let envelope = request(
      address: rawAddress,
      intent: ["kind": "app.ping"],
      requestID: "decode-address"
    )
    let data = try JSONSerialization.data(withJSONObject: envelope)
    return try XCTUnwrap(LocalControlRequest.decode(from: data).address)
  }

  fileprivate static func blockCurrentThread(for duration: TimeInterval) {
    Thread.sleep(forTimeInterval: duration)
  }

  fileprivate static func sendChunkedRequest(
    to socketPath: String,
    chunks: [Data],
    delayBetweenChunks: TimeInterval
  ) async throws -> LocalControlResponse {
    try await Task.detached {
      let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fileDescriptor >= 0 else {
        throw LocalControlSocketServer.ServerError.socketFailed(errno)
      }
      defer { close(fileDescriptor) }
      var noSignal: Int32 = 1
      setsockopt(
        fileDescriptor,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &noSignal,
        socklen_t(MemoryLayout<Int32>.size)
      )

      try LocalControlSocketServer.withSockaddr(path: socketPath) { pointer, length in
        guard connect(fileDescriptor, pointer, length) == 0 else {
          throw LocalControlSocketServer.ServerError.connectFailed(errno)
        }
      }

      for chunk in chunks {
        try LocalControlSocketServer.writeAll(chunk, to: fileDescriptor)
        usleep(useconds_t(delayBetweenChunks * 1_000_000))
      }
      shutdown(fileDescriptor, SHUT_WR)
      let data = try LocalControlSocketServer.readBoundedObject(
        from: fileDescriptor,
        maxBytes: LocalControlSocketServer.maxResponseBytes,
        timeout: 1
      )
      return try JSONDecoder.localControl.decode(LocalControlResponse.self, from: data)
    }.value
  }
}

private final class LocalControlEndpointAttemptRecorder: @unchecked Sendable {
  private(set) var paths: [String] = []

  func record(_ path: String) {
    paths.append(path)
  }
}

private final class LocalControlAcceptedDescriptorRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var descriptors: [Int32] = []

  func record(_ descriptor: Int32) {
    lock.lock()
    descriptors.append(descriptor)
    lock.unlock()
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return descriptors.count
  }
}

private final class LocalControlEndpointCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func increment() {
    lock.lock()
    count += 1
    lock.unlock()
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
}

extension LocalControlJSONValue {
  fileprivate var objectValue: [String: LocalControlJSONValue]? {
    if case .object(let value) = self {
      return value
    }
    return nil
  }

  fileprivate var arrayValue: [LocalControlJSONValue]? {
    if case .array(let value) = self {
      return value
    }
    return nil
  }
}

private final class LocalControlEndpointTestDirectory {
  let url: URL

  init() throws {
    url = URL(fileURLWithPath: "/tmp", isDirectory: true)
      .appendingPathComponent("ibudo-lc-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
      [.posixPermissions: NSNumber(value: Int16(0o700))],
      ofItemAtPath: url.path
    )
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }
}

extension LocalControlNormalizedActionResult {
  fileprivate var failure: LocalControlRequestError? {
    if case .failure(let failure) = self {
      return failure
    }
    return nil
  }

  fileprivate func get() throws -> LocalControlNormalizedAction {
    switch self {
    case .success(let action):
      return action
    case .failure(let failure):
      throw failure
    }
  }
}

@MainActor
private final class LocalControlEndpointFixture {
  let now = Date(timeIntervalSinceReferenceDate: 1_000)
  let workspaceStore: WorkspaceStore
  let identity: LocalControlRuntimeIdentity
  let traceLines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
  private var terminalContextProviders = TerminalContextProviderStore()
  private let tmuxIdentityRegistry = TmuxIdentityRegistry()

  init(duplicateBaseTabDisplayIndex: Bool = false) {
    let secondBaseTabIndex = duplicateBaseTabDisplayIndex ? 1 : 2
    workspaceStore = WorkspaceStore(
      restoredWorkspaces: [
        Self.workspace(
          id: "base",
          index: 1,
          selectedTabID: "tab-one-a",
          tabs: [
            Self.tab(id: "tab-one-a", index: 1, paneID: "pane-one-a-1", slotID: "slot-one-a-1"),
            Self.tab(
              id: "tab-one-b",
              index: secondBaseTabIndex,
              paneID: "pane-one-b-1",
              slotID: "slot-one-b-1"
            ),
          ],
          isDefault: true,
          now: now
        ),
        Self.workspace(
          id: "workspace-two",
          index: 2,
          selectedTabID: "tab-two-a",
          tabs: [
            Self.tab(id: "tab-two-a", index: 1, paneID: "pane-two-a-1", slotID: "slot-two-a-1"),
            Self.tab(id: "tab-two-b", index: 2, paneID: "pane-two-b-1", slotID: "slot-two-b-1"),
          ],
          isDefault: false,
          now: now
        ),
      ],
      selectedWorkspaceID: "base",
      now: now
    )
    identity = LocalControlRuntimeIdentity(
      appBootID: "boot-1",
      instanceID: "instance-1",
      now: { [now] in now }
    )
  }

  func bridge() -> LocalControlDispatchBridge {
    LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: workspaceStore,
        identity: identity,
        terminalContextProviders: { [weak self] in
          self?.terminalContextProviders.snapshot() ?? TerminalContextProviderStore().snapshot()
        }
      ),
      dispatcher: ActionDispatcher(registry: Self.registry())
    )
  }

  func endpoint(
    dispatcher: ActionDispatcher? = nil,
    runAction: LocalControlActionRunner? = nil,
    contextPreflight: LocalControlContextReadPreflight? = nil,
    sourcePolicy: LocalControlSourcePolicy = LocalControlSourcePolicy()
  ) -> LocalControlEndpoint {
    let dispatcher = dispatcher ?? ActionDispatcher(registry: Self.registry())
    return LocalControlEndpoint(
      identity: identity,
      workspaceStore: workspaceStore,
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: workspaceStore,
          identity: identity,
          terminalContextProviders: { [weak self] in
            self?.terminalContextProviders.snapshot() ?? TerminalContextProviderStore().snapshot()
          }
        ),
        dispatcher: dispatcher,
        runAction: runAction
      ),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
        identity: identity
      ),
      nvimTraceRecorder: NvimRuntimeTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
      ),
      tmuxTraceRecorder: TmuxRuntimeTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
      ),
      nvimLifecycle: LocalControlNvimProviderLifecycle(
        register: { [weak self] provider, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.recordNvimRegistration(provider, for: paneID)
          return terminalContextProviders.generation != generation
        },
        update: { [weak self] provider, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.recordNvimUpdate(provider, for: paneID)
          return terminalContextProviders.generation != generation
        },
        heartbeat: { [weak self] instanceID, lastSeenAt, staleAfter, receivedAt, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.recordNvimHeartbeat(
            instanceID: instanceID,
            lastSeenAt: lastSeenAt,
            receivedAt: receivedAt,
            staleAfter: staleAfter,
            for: paneID
          )
          return terminalContextProviders.generation != generation
        },
        unregister: { [weak self] instanceID, paneID in
          guard let self else { return false }
          let generation = terminalContextProviders.generation
          terminalContextProviders.unregisterNvimProvider(instanceID: instanceID, for: paneID)
          return terminalContextProviders.generation != generation
        },
        provider: { [weak self] paneID in
          self?.terminalContextProviders.snapshot().nvimProvider(for: paneID)
            ?? NvimTerminalContextProviderSnapshot()
        }
      ),
      tmuxLifecycle: LocalControlTmuxIdentityLifecycle(
        register: { [weak self] identity, instanceID in
          guard let self else { return .instanceMismatch }
          return tmuxIdentityRegistry.register(identity, instanceID: instanceID)
        },
        update: { [weak self] identity, instanceID in
          guard let self else { return .instanceMismatch }
          return tmuxIdentityRegistry.update(identity, instanceID: instanceID)
        },
        heartbeat: { [weak self] instanceID, observedAt, paneID in
          guard let self else { return false }
          guard tmuxIdentityRegistry.hasMatchingInstance(instanceID, for: paneID) else {
            return false
          }
          tmuxIdentityRegistry.heartbeat(
            instanceID: instanceID, observedAt: observedAt, for: paneID)
          return true
        },
        unregister: { [weak self] instanceID, paneID in
          guard let self else { return false }
          let generation = tmuxIdentityRegistry.generation
          tmuxIdentityRegistry.unregister(instanceID: instanceID, for: paneID)
          return tmuxIdentityRegistry.generation != generation
        },
        identityHint: { [weak self] paneID in
          self?.tmuxIdentityRegistry.identityHint(for: paneID)
        }
      ),
      contextPreflight: contextPreflight,
      sourcePolicy: sourcePolicy
    )
  }

  func recordNvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot, for paneID: PaneContentID
  ) {
    terminalContextProviders.recordNvimProvider(provider, for: paneID)
    identity.recordContextMutation(from: workspaceStore)
  }

  func nvimProvider(for paneID: PaneContentID) -> NvimTerminalContextProviderSnapshot {
    terminalContextProviders.snapshot().nvimProvider(for: paneID)
  }

  func tmuxProvider(for paneID: PaneContentID) -> TmuxTerminalContextProviderSnapshot {
    terminalContextProviders.snapshot().tmuxProvider(for: paneID)
  }

  func recordTmuxProvider(
    _ provider: TmuxTerminalContextProviderSnapshot, for paneID: PaneContentID
  ) {
    terminalContextProviders.recordTmuxProvider(provider, for: paneID)
    identity.recordContextMutation(from: workspaceStore)
  }

  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalContextProviders.snapshot()
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    tmuxIdentityRegistry.identityHint(for: paneID)
  }

  func refreshedContext(for context: ActionContextSnapshot) -> ActionContextSnapshot {
    let providers = terminalContextProviderSnapshot()
    var refreshed = context
    if let focusedPane = context.keyboardOwnerPane {
      refreshed.keyboardOwnerPane = paneContext(
        id: focusedPane.id,
        index: focusedPane.index,
        kind: focusedPane.kind,
        title: focusedPane.title,
        providers: providers
      )
    }
    if let lastTerminalLikePane = context.lastTerminalLikePane {
      let terminalContext = terminalContext(
        paneID: lastTerminalLikePane.id,
        paneKind: context.keyboardOwnerPane?.id == lastTerminalLikePane.id
          ? context.keyboardOwnerPane?.kind ?? .terminal
          : .terminal,
        providers: providers
      )
      refreshed.lastTerminalLikePane = TerminalLikeActionContext(
        id: lastTerminalLikePane.id,
        localCWD: terminalContext.localCWD,
        remoteCWD: terminalContext.remoteCWD?.path,
        resolvedTerminalContext: terminalContext
      )
    }
    return refreshed
  }

  private func paneContext(
    id paneID: PaneContentID,
    index: Int,
    kind: PaneKind,
    title: String,
    providers: TerminalContextProviderStoreSnapshot
  ) -> PaneActionContext {
    let terminalContext =
      kind.isTerminalLike
      ? terminalContext(paneID: paneID, paneKind: kind, providers: providers)
      : nil
    return PaneActionContext(
      id: paneID,
      index: index,
      kind: kind,
      title: title,
      localCWD: terminalContext?.localCWD,
      remoteCWD: terminalContext?.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  private func terminalContext(
    paneID: PaneContentID,
    paneKind: PaneKind,
    providers: TerminalContextProviderStoreSnapshot
  ) -> ResolvedTerminalContextSnapshot {
    TerminalContextResolver.resolve(
      pane: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: paneKind,
        terminalContext: TerminalPaneContext(
          requestedCWD: "/workspace/project",
          reportedCWD: "/workspace/project"
        ),
        fallbackTitle: "Terminal"
      ),
      workspaceID: "base",
      workspaceTabID: "tab-one-a",
      providers: providers,
      now: now
    )
  }

  func replacePane(id paneID: PaneContentID, in tabID: WorkspaceTabID, with pane: PaneContentRecord)
  {
    for workspace in workspaceStore.workspaces
    where workspace.tabStore.tabs.contains(where: { $0.id == tabID }) {
      _ = workspace.tabStore.replacePaneContent(paneID, with: pane, in: tabID)
      identity.recordContextMutation(from: workspaceStore)
      return
    }
  }

  func response(from endpoint: LocalControlEndpoint, request: [String: Any]) throws
    -> LocalControlResponse
  {
    try responseData(
      from: endpoint,
      data: JSONSerialization.data(withJSONObject: request)
    )
  }

  func responseData(from endpoint: LocalControlEndpoint, data: Data) throws -> LocalControlResponse
  {
    try JSONDecoder.localControl.decode(LocalControlResponse.self, from: endpoint.handle(data))
  }

  func responseAsync(from endpoint: LocalControlEndpoint, request: [String: Any]) async throws
    -> LocalControlResponse
  {
    try await responseDataAsync(
      from: endpoint,
      data: JSONSerialization.data(withJSONObject: request)
    )
  }

  func responseDataAsync(from endpoint: LocalControlEndpoint, data: Data) async throws
    -> LocalControlResponse
  {
    try await JSONDecoder.localControl.decode(
      LocalControlResponse.self,
      from: endpoint.handleAsync(data)
    )
  }

  func validPaneAddress(
    workspace: String = "workspace:base",
    workspaceTab: String = "tab:tab-one-a",
    pane: String = "pane:pane-one-a-1"
  ) -> [String: Any] {
    [
      "window": "window:main",
      "workspace": workspace,
      "workspace_tab": workspaceTab,
      "pane": pane,
      "origin_workspace": workspace,
      "origin_workspace_tab": workspaceTab,
      "origin_pane": pane,
      "app_boot_id": identity.appBootID,
      "context_generation": identity.contextGeneration,
    ]
  }

  func validTabAddress() -> [String: Any] {
    [
      "window": "window:main",
      "workspace": "workspace:base",
      "workspace_tab": "tab:tab-one-a",
      "origin_workspace": "workspace:base",
      "origin_workspace_tab": "tab:tab-one-a",
      "app_boot_id": identity.appBootID,
      "context_generation": identity.contextGeneration,
    ]
  }

  func address(
    window: String? = nil,
    workspace: String? = nil,
    workspaceTab: String? = nil,
    pane: String? = nil,
    originWorkspace: String? = nil,
    originWorkspaceTab: String? = nil,
    originPane: String? = nil,
    appBootID: String? = nil,
    contextGeneration: Int? = nil
  ) -> LocalControlAddress {
    var address: [String: Any] = [:]
    address["window"] = window
    address["workspace"] = workspace
    address["workspace_tab"] = workspaceTab
    address["pane"] = pane
    address["origin_workspace"] = originWorkspace
    address["origin_workspace_tab"] = originWorkspaceTab
    address["origin_pane"] = originPane
    address["app_boot_id"] = appBootID
    address["context_generation"] = contextGeneration
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "decode-address",
      "source": ["kind": "helper", "tool": "tests"],
      "address": address,
      "intent": ["kind": "app.ping"],
    ]
    let data = try! JSONSerialization.data(withJSONObject: envelope)
    return try! LocalControlRequest.decode(from: data).address!
  }

  static func registry() -> ActionRegistry {
    try! ActionRegistry(descriptors: [
      descriptor(
        id: "pane.focus",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string),
        ]),
      descriptor(
        id: "pane.focus_left",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.focus_right",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.focus_up",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.focus_down",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      descriptor(
        id: "pane.split_with_pane",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string),
          "target_slot_id": ActionPayloadField(.string),
          "edge": ActionPayloadField(.string),
        ]),
      descriptor(
        id: "pane.rename",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
          "title": ActionPayloadField(.string),
        ]),
      descriptor(
        id: "workspace_tab.goto",
        fields: [
          "index": ActionPayloadField(.number)
        ]),
      descriptor(
        id: "workspace_tab.select",
        fields: [
          "workspace_tab_id": ActionPayloadField(.string)
        ]),
    ])
  }

  static func descriptor(
    id: ActionID,
    fields: [String: ActionPayloadField],
    requiresConfirmation: Bool = false,
    handler: @escaping ActionHandler = { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: id.rawValue,
      category: .pane,
      context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: fields),
      sideEffects: [],
      requiresConfirmation: requiresConfirmation,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: handler
    )
  }

  private static func workspace(
    id: WorkspaceID,
    index: Int,
    selectedTabID: WorkspaceTabID,
    tabs: [WorkspaceTabRecord],
    isDefault: Bool,
    now: Date
  ) -> RestoredWorkspaceRecord {
    RestoredWorkspaceRecord(
      id: id,
      displayIndex: index,
      name: isDefault ? "base" : "Workspace \(index)",
      isDefault: isDefault,
      selectedTabID: selectedTabID,
      tabs: tabs,
      createdAt: now,
      updatedAt: now
    )
  }

  private static func tab(
    id: WorkspaceTabID,
    index: Int,
    paneID: PaneContentID,
    slotID: PaneSlotID
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: id,
      displayIndex: index,
      fallbackTitle: "Tab \(index)",
      layoutState: .initial(
        slotID: slotID, paneContentID: paneID, now: Date(timeIntervalSinceReferenceDate: 1_000)),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/tmp"),
          fallbackTitle: "Terminal \(index)"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: paneID,
        lastFocusedTerminalLikePaneContentID: paneID,
        focusHistory: [paneID]
      ),
      createdAt: Date(timeIntervalSinceReferenceDate: 1_000),
      updatedAt: Date(timeIntervalSinceReferenceDate: 1_000)
    )
  }
}
