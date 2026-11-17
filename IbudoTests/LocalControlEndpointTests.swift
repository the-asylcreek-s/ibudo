import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

@MainActor
final class LocalControlEndpointTests: XCTestCase {
  func testDiscoveryPublicationUsesPrivateFileAndRejectsSymlinkDirectory() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let uid = Int(getuid())
    let recordURL = directory.url.appendingPathComponent("endpoint.json")
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url], discoveryRecordURL: recordURL, currentUserID: uid)
    let publication = try store.preparePublication(
      appBootID: "boot", instanceID: "instance", bundleID: "tests", pid: getpid(),
      capabilities: [], actions: [])
    try store.publish(publication)
    var info = stat()
    XCTAssertEqual(lstat(recordURL.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    XCTAssertEqual(chmod(recordURL.path, 0o644), 0)
    try store.publish(publication)
    XCTAssertEqual(lstat(recordURL.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)

    let link = directory.url.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory.url)
    let unsafeStore = LocalControlDiscoveryStore(
      candidates: [link], discoveryRecordURL: link.appendingPathComponent("unsafe.json"),
      currentUserID: uid)
    XCTAssertThrowsError(try unsafeStore.preparePublication(
      appBootID: "boot", instanceID: "instance", bundleID: "tests", pid: getpid(),
      capabilities: [], actions: []))
    try unsafeStore.publish(publication)
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: directory.url.appendingPathComponent("unsafe.json").path))
  }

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

  func testRepublishUpdatesOnlyItsOwnDiscoveryRecord() throws {
    let directory = try LocalControlEndpointTestDirectory()
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid())
    )
    func publication(_ instanceID: String) throws -> LocalControlDiscoveryStore.Publication {
      try store.preparePublication(
        appBootID: "boot-1", instanceID: instanceID, bundleID: "com.ibudo.tests",
        pid: getpid(), capabilities: [], actions: [])
    }
    let own = try publication("own-instance")
    try store.publish(own)

    let republished = store.republish(own, appBootID: "server-1")
    XCTAssertEqual(try store.readDiscoveryRecord()?.appBootID, "server-1")

    try store.publish(try publication("other-instance"))
    _ = store.republish(republished, appBootID: "server-2")
    XCTAssertEqual(try store.readDiscoveryRecord()?.instanceID, "other-instance")
    XCTAssertEqual(try store.readDiscoveryRecord()?.appBootID, "boot-1")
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

  func testSocketResponseWriteFailureRecordsSafeCorrelatedDiagnostic() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let socketPath = directory.url.appendingPathComponent("write.sock").path
    let recorded = expectation(description: "write failure recorded")
    let server = LocalControlSocketServer(
      socketPath: socketPath,
      configureAcceptedClient: { descriptor in
        var value: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout.size(ofValue: value)))
        shutdown(descriptor, SHUT_WR)
      },
      rejectionRecorder: { response in
        XCTAssertEqual(response.requestID, "accepted-comment")
        XCTAssertEqual(response.error?.diagnosticCode, "response_write_failed")
        XCTAssertNil(response.error?.detail)
        recorded.fulfill()
      }
    ) { _ in LocalControlResponse.success(requestID: "accepted-comment").encoded() }
    try await server.start()
    defer { server.stop() }
    _ = try? await LocalControlSocketServer.sendOneRequest(
      to: socketPath, request: Self.appPingRequest())
    await fulfillment(of: [recorded], timeout: 2)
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
}

extension LocalControlEndpointTests {
  private static func appPingRequest(requestID: String = "ping-1") throws -> Data {
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": requestID,
      "source": ["kind": "helper", "tool": "tests"],
      "intent": ["kind": "app.ping"],
    ]
    return try JSONSerialization.data(withJSONObject: envelope)
  }

  private static func rawAddress(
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

  private static func address(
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

  private static func blockCurrentThread(for duration: TimeInterval) {
    Thread.sleep(forTimeInterval: duration)
  }

  private static func sendChunkedRequest(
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
