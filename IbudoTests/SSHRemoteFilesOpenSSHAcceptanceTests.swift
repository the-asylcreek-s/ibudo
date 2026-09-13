import Foundation
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class SSHRemoteFilesOpenSSHAcceptanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_FILES_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_REMOTE_FILES_ACCEPTANCE=1 to run headless remote-files acceptance."
    )
  }

  func testManualSSHReadsFilesThroughAuthenticatedHelper() async throws {
    try await assertRemoteFiles(profile: false)
  }

  func testProfileSSHReadsFilesThroughAuthenticatedHelper() async throws {
    try await assertRemoteFiles(profile: true)
  }

  private func assertRemoteFiles(profile: Bool) async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()
    let capability = acceptance.capability
    let traceURL = fixture.rootURL.appendingPathComponent("remote-files.ndjson")
    let traceWriter = RuntimeTraceFileWriter(traceURL: traceURL)
    let traceRecorder = RuntimeTraceRecorder(writer: traceWriter)
    let adapter = SSHRemoteCWDCapturingTerminalAdapter()
    let coordinator = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)),
      temporaryDirectoryURL: capability.temporaryDirectoryURL,
      systemConfigURL: capability.systemConfigURL)
    let registry = TerminalRuntimeRegistry(
      adapter: adapter, sshRemoteCapabilityRuntime: coordinator,
      traceRecorder: { event in
        guard event.name == "terminal.ssh.remote_files_operation" else { return }
        TerminalRuntimeBootstrap.recordTraceEvent(
          event, runtimeTraceRecorder: traceRecorder, activityEventStore: nil)
      })
    let paneID = PaneContentID("ssh-files-\(UUID().uuidString)")
    defer { registry.destroy(paneID) }
    addTeardownBlock { @MainActor in
      registry.destroy(paneID)
      for _ in 0..<500 {
        if try capability.liveTransportProcessIdentities().isEmpty { return }
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTFail("Fixture-owned capability transports remained after registry teardown")
    }
    let session: SSHRemoteCWDAcceptanceSession
    do {
      session = try await acceptance.prepareSession(
        paneID: paneID,
        identity: profile ? capability.profileIdentity : capability.manualIdentity,
        registry: registry, adapter: adapter)
    } catch {
      let diagnostic =
        registry.sshRemoteCapabilitySnapshot(for: paneID)?.diagnostic?.rawValue ?? "none"
      XCTFail("Capability bootstrap failed with diagnostic: \(diagnostic)")
      throw error
    }
    XCTAssertTrue(capability.installedHelperExists)
    XCTAssertEqual(
      Set(try capability.liveTransportProcessIdentities().map(\.role)), [.primary, .filesystem])

    let root = capability.remoteHomeURL.appendingPathComponent("files")
    let changedRoot = capability.remoteHomeURL.appendingPathComponent("changed-files")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: changedRoot, withIntermediateDirectories: true)
    try Data("0123456789\n".utf8).write(to: root.appendingPathComponent("text.txt"))
    try Data([0, 1, 2, 255]).write(to: root.appendingPathComponent("binary.dat"))
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("link.txt"),
      withDestinationURL: root.appendingPathComponent("text.txt"))
    try Data("fresh".utf8).write(to: changedRoot.appendingPathComponent("fresh.txt"))
    let startup = capability.remoteHomeURL.appendingPathComponent(".bashrc")
    try Data(". \"$HOME/.ibudo/shell-integration/ibudo.bash\"\n".utf8).write(to: startup)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: startup.path)
    let process = try SSHRemoteCWDInteractiveProcess(
      invocation: session.launch.argv, environment: session.launch.childEnvironment,
      remoteCommand: SSHRemoteCWDAcceptanceShell.bash.remoteCommand(
        home: capability.remoteHomeURL.path),
      outputDirectoryURL: capability.temporaryDirectoryURL)
    try process.send("cd \"$HOME/files\"\nprintf 'IBUDO_FILES_READY\\n'\n")
    _ = try await process.waitForMarker("IBUDO_FILES_READY")
    try await acceptance.waitForRemoteCWD(root.path, paneID: paneID, registry: registry)
    XCTAssertTrue(process.isRunning)
    XCTAssertTrue(registry.focus(paneID))
    let target = try targetForReportedCWD(registry: registry, paneID: paneID)
    let cwd = try XCTUnwrap(registry.sshRemoteCWDSnapshot(for: paneID))
    let binding = try XCTUnwrap(registry.sshRemoteCWDBindings[paneID])
    var forbiddenTraceValues: Set<String> = [
      root.path, changedRoot.path, capability.remoteHomeURL.path,
      capability.installedHelperURL.path, paneID.rawValue,
      cwd.remoteCapabilitySessionID, cwd.reporterInstanceID.rawValue,
      binding.channel.environmentValue, "text.txt", "binary.dat", "link.txt", "missing.txt",
      "fresh.txt", "0123456789\n", "fresh", "127.0.0.1", "ssh-remote-capability-loopback",
    ]
    forbiddenTraceValues.formUnion(
      binding.channel.environmentValue.split(separator: ".").dropFirst().map(String.init))
    if case .profile(let profileID, _, _) = capability.profileIdentity {
      forbiddenTraceValues.insert(profileID.uuidString)
    }

    let listing = try await registry.readRemoteFiles(
      target: target,
      request: SSHRemoteFilesRequest(method: .list, root: root.path, path: root.path))
    guard case .list(let entries) = listing else { return XCTFail("Expected listing") }
    XCTAssertEqual(Set(entries.map(\.name)), ["text.txt", "binary.dat", "link.txt"])
    XCTAssertEqual(entries.first { $0.name == "link.txt" }?.kind, .symlink)
    let metadata = try await registry.readRemoteFiles(
      target: target,
      request: SSHRemoteFilesRequest(
        method: .stat, root: root.path,
        path: root.appendingPathComponent("text.txt").path))
    XCTAssertEqual(metadata, .stat(.init(kind: .file, size: 11)))
    let text = try await read(
      registry: registry, target: target, name: "text.txt", offset: 0, count: 64)
    XCTAssertEqual(
      text,
      .read(
        .init(
          kind: .file, size: 11, offset: 0,
          text: "0123456789\n", isBinary: false, hasMore: false)))
    let bounded = try await read(
      registry: registry, target: target, name: "text.txt", offset: 3, count: 4)
    XCTAssertEqual(
      bounded,
      .read(
        .init(
          kind: .file, size: 11, offset: 3,
          text: "3456", isBinary: false, hasMore: true)))
    let binary = try await read(
      registry: registry, target: target, name: "binary.dat", offset: 0, count: 64)
    guard case .read(let binaryRead) = binary else { return XCTFail("Expected binary read") }
    XCTAssertTrue(binaryRead.isBinary)
    XCTAssertNil(binaryRead.text)
    try await assertReadError(.notFound, registry: registry, target: target, name: "missing.txt")
    try await assertReadError(.invalidPath, registry: registry, target: target, name: "link.txt")

    try process.send("cd \"$HOME/changed-files\"\nprintf 'IBUDO_FILES_CHANGED\\n'\n")
    _ = try await process.waitForMarker("IBUDO_FILES_CHANGED")
    try await acceptance.waitForRemoteCWD(changedRoot.path, paneID: paneID, registry: registry)
    do {
      _ = try await read(registry: registry, target: target, name: "text.txt", offset: 0, count: 64)
      XCTFail("Old reported root must be stale")
    } catch { XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext) }
    let changedTarget = try targetForReportedCWD(registry: registry, paneID: paneID)
    let fresh = try await read(
      registry: registry, target: changedTarget, name: "fresh.txt", offset: 0, count: 64)
    XCTAssertEqual(
      fresh,
      .read(
        .init(
          kind: .file, size: 5, offset: 0,
          text: "fresh", isBinary: false, hasMore: false)))
    try capability.killInstalledHelper(transport: .filesystem)
    for _ in 0..<500 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .degraded { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: paneID)?.state, .degraded)
    XCTAssertNil(registry.sshRemoteCWDSnapshot(for: paneID))
    do {
      _ = try await read(
        registry: registry, target: changedTarget, name: "fresh.txt", offset: 0, count: 64)
      XCTFail("Ended filesystem transport must not serve files")
    } catch { XCTAssertEqual(error as? SSHRemoteFilesError, .unavailable) }
    XCTAssertTrue(process.isRunning)
    try process.send("printf 'IBUDO_FILES_SHELL_USABLE\\n'\n")
    _ = try await process.waitForMarker("IBUDO_FILES_SHELL_USABLE")
    _ = try process.finish()
    traceWriter.flushForTesting()
    try assertPersistedTraces(
      at: traceURL, profile: profile, forbiddenValues: forbiddenTraceValues)
    registry.destroy(paneID)
    try await acceptance.waitUntilEnded(paneID: paneID, registry: registry)
  }

  private func assertPersistedTraces(
    at url: URL, profile: Bool, forbiddenValues: Set<String>
  ) throws {
    let data = try Data(contentsOf: url)
    let lines = try XCTUnwrap(String(data: data, encoding: .utf8)).split(separator: "\n")
    let records = try lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    let expected: [(String, String, String?, Int?, Int?)] = [
      ("fs.list", "success", nil, 3, nil),
      ("fs.stat", "success", nil, nil, nil),
      ("fs.read", "success", nil, nil, 11),
      ("fs.read", "success", nil, nil, 4),
      ("fs.read", "success", nil, nil, nil),
      ("fs.read", "read_failure", "not_found", nil, nil),
      ("fs.read", "read_failure", "invalid_path", nil, nil),
      ("fs.read", "stale_context", nil, nil, nil),
      ("fs.read", "success", nil, nil, 5),
      ("fs.read", "unavailable", nil, nil, nil),
    ]
    XCTAssertEqual(records.count, expected.count)
    var traceIDs: Set<String> = []
    var spanIDs: Set<String> = []
    for (record, expected) in zip(records, expected) {
      XCTAssertEqual(
        Set(record.keys),
        [
          "name", "category", "traceId", "spanId", "startedAt", "endedAt", "durationMs",
          "status", "attributes", "events",
        ])
      XCTAssertTrue(try XCTUnwrap(record["events"] as? [Any]).isEmpty)
      XCTAssertEqual(record["name"] as? String, "terminal.ssh.remote_files_operation")
      XCTAssertEqual(record["status"] as? String, expected.1 == "success" ? "succeeded" : "failed")
      let traceID = try XCTUnwrap(record["traceId"] as? String)
      let spanID = try XCTUnwrap(record["spanId"] as? String)
      XCTAssertFalse(traceID.isEmpty)
      XCTAssertFalse(spanID.isEmpty)
      XCTAssertTrue(traceIDs.insert(traceID).inserted)
      XCTAssertTrue(spanIDs.insert(spanID).inserted)
      let attributes = try XCTUnwrap(record["attributes"] as? [String: String])
      var expectedAttributes = ["files_method": expected.0, "files_result": expected.1]
      expectedAttributes["files_read_error"] = expected.2
      expectedAttributes["files_count"] = expected.3.map(String.init)
      expectedAttributes["files_bytes"] = expected.4.map(String.init)
      let duration = try XCTUnwrap(attributes["files_duration_ms"].flatMap(Int.init))
      XCTAssertTrue((0...600_000).contains(duration))
      expectedAttributes["files_duration_ms"] = String(duration)
      XCTAssertEqual(attributes, expectedAttributes)
    }
    XCTAssertEqual(
      SSHOpenSSHTracePrivacyAuditor.violations(
        in: records, forbiddenStrings: forbiddenValues, forbiddenIntegers: []), [])
    let searchable = String(
      decoding: try JSONSerialization.data(
        withJSONObject: records, options: .withoutEscapingSlashes),
      as: UTF8.self)
    for value in forbiddenValues where value.utf8.count >= 12 {
      XCTAssertFalse(searchable.contains(value), "Persisted Files trace contains private context")
    }
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.plain-text")
    attachment.name = "ssh04-\(profile ? "profile" : "manual")-files-traces.ndjson"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func targetForReportedCWD(
    registry: TerminalRuntimeRegistry, paneID: PaneContentID
  ) throws -> TerminalContextTarget {
    let cwd = try XCTUnwrap(registry.sshRemoteCWDSnapshot(for: paneID))
    XCTAssertEqual(cwd.location.trust, .reported)
    return ResolvedTerminalContextSnapshot(
      workspaceID: "files-workspace", workspaceTabID: "files-tab", paneContentID: paneID,
      paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: cwd.capabilityConnectionGeneration,
      remoteCapabilitySessionID: cwd.remoteCapabilitySessionID,
      remoteCWD: cwd.location, cwdSource: .sshRemote
    ).contextTarget
  }

  private func read(
    registry: TerminalRuntimeRegistry, target: TerminalContextTarget,
    name: String, offset: Int64, count: Int
  ) async throws -> SSHRemoteFilesResponse {
    let root = try XCTUnwrap(target.path)
    return try await registry.readRemoteFiles(
      target: target,
      request: SSHRemoteFilesRequest(
        method: .read, root: root, path: root + "/" + name,
        offset: offset, maxBytes: count))
  }

  private func assertReadError(
    _ expected: SSHRemoteFilesReadError, registry: TerminalRuntimeRegistry,
    target: TerminalContextTarget, name: String
  ) async throws {
    do {
      _ = try await read(registry: registry, target: target, name: name, offset: 0, count: 64)
      XCTFail("Expected bounded read failure \(expected.rawValue)")
    } catch { XCTAssertEqual(error as? SSHRemoteFilesError, .readFailure(expected)) }
  }
}
