import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import Testing

@Test func localControlDiscoveryRecordRoundTripsStableFields() throws {
  let record = localControlDiscoveryRecord(socketPath: "/tmp/ibudo.sock")
  let decoded = try JSONDecoder.localControl.decode(
    LocalControlDiscoveryRecord.self,
    from: JSONEncoder.localControl.encode(record)
  )

  expectEqual(decoded.protocolName, "ibudo-control")
  expectEqual(decoded.schemaVersion, 1)
  expectEqual(decoded.appBootID, "boot-1")
  expectEqual(decoded.instanceID, "instance-1")
  expectEqual(decoded.pid, 42)
  expectEqual(decoded.bundleID, "dev.asyl.ibudo")
  expectEqual(decoded.socketPath, "/tmp/ibudo.sock")
  expectEqual(decoded.capabilities, ["app.ping", "action.run"])
  expectEqual(decoded.actions, ["pane.focus_left"])
}

@Test func localControlDiscoveryRecordRejectsUnboundedFields() throws {
  let longString = String(repeating: "x", count: LocalControlDiscoveryRecord.maxStringLength + 1)
  expectThrowsError(
    try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "app_boot_id": "\(longString)",
          "instance_id": "instance-1",
          "pid": 42,
          "bundle_id": "dev.asyl.ibudo",
          "socket_path": "/tmp/ibudo.sock",
          "started_at": "1970-01-01T00:01:40Z",
          "capabilities": ["app.ping"],
          "actions": ["pane.focus_left"]
        }
        """))
  )

  let tooManyCapabilities = Array(
    repeating: #""app.ping""#,
    count: LocalControlDiscoveryRecord.maxCapabilitiesCount + 1
  ).joined(separator: ",")
  expectThrowsError(
    try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "app_boot_id": "boot-1",
          "instance_id": "instance-1",
          "pid": 42,
          "bundle_id": "dev.asyl.ibudo",
          "socket_path": "/tmp/ibudo.sock",
          "started_at": "1970-01-01T00:01:40Z",
          "capabilities": [\(tooManyCapabilities)],
          "actions": ["pane.focus_left"]
        }
        """))
  )

  let tooManyActions = Array(
    repeating: #""pane.focus_left""#,
    count: LocalControlDiscoveryRecord.maxActionsCount + 1
  ).joined(separator: ",")
  expectThrowsError(
    try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "app_boot_id": "boot-1",
          "instance_id": "instance-1",
          "pid": 42,
          "bundle_id": "dev.asyl.ibudo",
          "socket_path": "/tmp/ibudo.sock",
          "started_at": "1970-01-01T00:01:40Z",
          "capabilities": ["app.ping"],
          "actions": [\(tooManyActions)]
        }
        """))
  )
}

@Test func localControlProbePrefersEnvironmentSocketAndValidatesEndpoint() throws {
  var checkedPID: Int32?
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: {
      Issue.record("Discovery fallback should not be read")
      return nil
    },
    fileMetadata: { path in
      expectEqual(path, "/env.sock")
      return LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(),
        processID: 42
      )
    },
    processIsAlive: { pid in
      checkedPID = pid
      return true
    },
    connect: { path in
      expectEqual(path, "/env.sock")
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: { Date() }
  )

  switch probe.probe(requestID: "probe_env", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectEqual(record.socketPath, "/env.sock")
    expectEqual(checkedPID, 42)
  case .failure(let response):
    Issue.record(
      "Expected compatible endpoint, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlProbeConnectsEnvironmentSocketBeforeEndpointPIDValidation() throws {
  var checkedPID: Int32?
  var didConnect = false
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: { nil },
    fileMetadata: { path in
      expectEqual(path, "/env.sock")
      return LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date()
      )
    },
    processIsAlive: { pid in
      checkedPID = pid
      return pid == 42
    },
    connect: { path in
      didConnect = true
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: { Date() }
  )

  switch probe.probe(requestID: "probe_env_endpoint_pid", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectTrue(didConnect)
    expectEqual(record.socketPath, "/env.sock")
    expectEqual(checkedPID, 42)
  case .failure(let response):
    Issue.record(
      "Expected compatible endpoint, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlProbeAcceptsLiveEnvironmentSocketWithStaleModificationDate() throws {
  var didConnect = false
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: { nil },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(timeIntervalSince1970: 0)
      )
    },
    processIsAlive: { _ in true },
    connect: { path in
      didConnect = true
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: {
      Date(timeIntervalSince1970: LocalControlDiscoveryProbe.endpointFreshnessInterval + 1)
    }
  )

  switch probe.probe(requestID: "probe_env_stale_mtime", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectTrue(didConnect)
    expectEqual(record.socketPath, "/env.sock")
  case .failure(let response):
    Issue.record(
      "Expected compatible endpoint, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlProbeRejectsDeadEnvironmentEndpoint() throws {
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: { nil },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(),
        processID: 42
      )
    },
    processIsAlive: { _ in false },
    connect: { _ in .compatible(localControlDiscoveryRecord(socketPath: "/env.sock")) },
    currentUserID: 501,
    now: { Date() }
  )

  expectProbeResultFailure(probe.probe(requestID: "probe_dead_env"), code: .appUnavailable)
}

@Test func localControlProbeFallsBackToDiscoveryRecord() throws {
  let probe = LocalControlDiscoveryProbe(
    environment: [:],
    discoveryRecord: { localControlDiscoveryRecord(socketPath: "/record.sock") },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(ownerUserID: 501, kind: .socket, modificationDate: Date())
    },
    processIsAlive: { pid in pid == 42 },
    connect: { path in .compatible(localControlDiscoveryRecord(socketPath: path)) },
    currentUserID: 501,
    now: { Date() }
  )

  switch probe.probe(requestID: "probe_record", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectEqual(record.socketPath, "/record.sock")
  case .failure:
    Issue.record("Expected discovery fallback endpoint")
  }
}

@Test func localControlProbeRejectsDiscoveryEndpointWithStaleSocketModificationDate() throws {
  let record = localControlDiscoveryRecord(socketPath: "/record.sock")
  var didConnect = false
  let probe = LocalControlDiscoveryProbe(
    environment: [:],
    discoveryRecord: { record },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(timeIntervalSince1970: 0)
      )
    },
    processIsAlive: { _ in true },
    connect: { path in
      didConnect = true
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: {
      Date(timeIntervalSince1970: LocalControlDiscoveryProbe.endpointFreshnessInterval + 1)
    }
  )

  expectProbeResultFailure(
    probe.probe(requestID: "probe_stale_mtime_connectable", expectedAppBootID: "boot-1"),
    code: .appUnavailable
  )
  expectFalse(didConnect)
}

@Test func localControlProbeClassifiesProtocolSchemaAndAvailabilityFailures() throws {
  let base = localControlDiscoveryRecord(socketPath: "/record.sock")

  expectProbeFailure(
    record: LocalControlDiscoveryRecord(
      protocolName: "other",
      schemaVersion: 1,
      appBootID: base.appBootID,
      instanceID: base.instanceID,
      pid: base.pid,
      bundleID: base.bundleID,
      socketPath: base.socketPath,
      startedAt: base.startedAt,
      capabilities: base.capabilities,
      actions: base.actions
    ),
    code: .unsupportedProtocol
  )
  expectProbeFailure(record: base.with(schemaVersion: 2), code: .unsupportedProtocol)
  expectProbeFailure(record: base.with(appBootID: "old-boot"), code: .appUnavailable)
  expectProbeFailure(record: base.with(pid: 999), alive: false, code: .appUnavailable)
  expectProbeFailure(record: base, ownerUserID: 502, code: .appUnavailable)
  expectProbeFailure(record: base, fileKind: .regular, code: .appUnavailable)
  expectProbeFailure(
    record: base,
    modificationDate: Date(timeIntervalSince1970: 0),
    now: Date(timeIntervalSince1970: LocalControlDiscoveryProbe.endpointFreshnessInterval + 1),
    connect: .unreachable,
    code: .appUnavailable
  )
  expectProbeFailure(record: base, connect: .unreachable, code: .appUnavailable)
  expectProbeFailure(record: base, connect: .controlUnavailable, code: .controlUnavailable)
}
