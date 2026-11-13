import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
extension SessionSnapshotProjectionTests {
  func testManagedResourceSurvivesSessionPayloadSanitization() throws {
    var context = SessionRestoreFixture.sshTerminalContext(rawHost: "saved")
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    context.serverResource = resource
    context.closePending = true
    context.updateRemoteCapabilitySessionID("live-helper-session")
    let payload = SessionRestoreFixture.panePayload(
      id: PaneContentID("pane-managed"), tabID: WorkspaceTabID("tab-managed"), kind: .sshTerminal,
      terminalContext: nil, sshTerminalContext: context)
    let data = try JSONEncoder().encode(payload)
    let restored = try JSONDecoder().decode(SessionPanePayloadV1.self, from: data)
    XCTAssertEqual(restored.sshTerminalContext?.serverResource, resource)
    XCTAssertEqual(restored.sshTerminalContext?.closePending, true)
    XCTAssertNil(restored.sshTerminalContext?.remoteCapabilitySessionID)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("live-helper-session"))
  }

  func testPendingCloseSurvivesSessionPayloadSanitization() throws {
    var context = SessionRestoreFixture.sshTerminalContext(rawHost: "saved")
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    context.pendingServerConnection = operation
    context.closePending = true
    let payload = SessionRestoreFixture.panePayload(
      id: PaneContentID("pane-managed"), tabID: WorkspaceTabID("tab-managed"), kind: .sshTerminal,
      terminalContext: nil, sshTerminalContext: context)
    let restored = try JSONDecoder().decode(
      SessionPanePayloadV1.self, from: JSONEncoder().encode(payload))
    XCTAssertEqual(restored.sshTerminalContext?.pendingServerConnection, operation)
    XCTAssertEqual(restored.sshTerminalContext?.closePending, true)
    XCTAssertNil(restored.sshTerminalContext?.serverResource)
  }

  func testProjectionPersistsSSHTerminalContextSeparatelyFromLocalTerminalContext() throws {
    let liveSentinels = [
      "remoteCapabilitySessionID": "SSH_REMOTE_CAPABILITY_LIVE_SESSION_ID_SENTINEL",
      "generation": "SSH_REMOTE_CAPABILITY_LIVE_GENERATION_SENTINEL",
      "processID": "SSH_REMOTE_CAPABILITY_LIVE_PROCESS_ID_SENTINEL",
      "exitReport": "SSH_REMOTE_CAPABILITY_LIVE_EXIT_REPORT_SENTINEL",
      "terminalBytes": "SSH_REMOTE_CAPABILITY_LIVE_TERMINAL_BYTES_SENTINEL",
      "promptState": "SSH_REMOTE_CAPABILITY_LIVE_PROMPT_SENTINEL",
      "trustState": "SSH_REMOTE_CAPABILITY_LIVE_TRUST_SENTINEL",
      "authenticationState": "SSH_REMOTE_CAPABILITY_LIVE_AUTH_SENTINEL",
      "helperVersion": "SSH_REMOTE_CAPABILITY_LIVE_HELPER_VERSION_SENTINEL",
      "helperPath": "SSH_REMOTE_CAPABILITY_LIVE_HELPER_PATH_SENTINEL",
      "manifestDigest": "SSH_REMOTE_CAPABILITY_LIVE_DIGEST_SENTINEL",
      "socketPath": "SSH_REMOTE_CAPABILITY_LIVE_SOCKET_SENTINEL",
      "requests": "SSH_REMOTE_CAPABILITY_LIVE_REQUEST_SENTINEL",
      "frames": "SSH_REMOTE_CAPABILITY_LIVE_FRAME_SENTINEL",
      "challenge": "SSH_REMOTE_CAPABILITY_LIVE_CHALLENGE_SENTINEL",
      "sessionSecret": "SSH_REMOTE_CAPABILITY_LIVE_SECRET_SENTINEL",
      "registrations": "SSH_REMOTE_CAPABILITY_LIVE_REGISTRATION_SENTINEL",
      "environment": "SSH_REMOTE_CAPABILITY_LIVE_ENVIRONMENT_SENTINEL",
      "credentialLinks": "SSH_REMOTE_CAPABILITY_LIVE_CREDENTIAL_SENTINEL",
    ]
    let store = sshProjectionStore(
      pane: PaneContentRecord(
        id: "pane-ssh",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SessionRestoreFixture.sshTerminalContext(
          rawHost: "prod",
          reportedRemoteCWD: RemoteLocation(
            authority: "prod",
            path: "/reported",
            trust: .reported
          ),
          remoteCapabilitySessionID: liveSentinels["remoteCapabilitySessionID"],
          remoteCapabilityState: .unavailable,
          processState: .launchFailed,
          programTitle: "ssh prod"
        ),
        fallbackTitle: "ssh prod"
      ),
      slotID: "slot-ssh"
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payloadJSON = try XCTUnwrap(snapshot.paneTabs.first?.payload)
    let payload = try sshProjectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(payloadJSON.utf8)
    )

    XCTAssertEqual(snapshot.paneTabs.first?.kind, PaneKind.sshTerminal.rawValue)
    XCTAssertEqual(payload.kind, PaneKind.sshTerminal.rawValue)
    XCTAssertNil(payload.terminalContext)
    guard case .profile(_, _, let snapshot) = payload.sshTerminalContext?.launchIdentity else {
      XCTFail("Expected persisted SSH profile identity")
      return
    }
    XCTAssertEqual(snapshot.address, "prod")
    XCTAssertEqual(payload.sshTerminalContext?.requestedRemoteCWD?.path, "/srv/app")
    XCTAssertNil(payload.sshTerminalContext?.reportedRemoteCWD)
    XCTAssertNil(payload.sshTerminalContext?.remoteCapabilitySessionID)
    XCTAssertEqual(payload.sshTerminalContext?.remoteCapabilityState, .notStarted)
    XCTAssertEqual(payload.sshTerminalContext?.processState, .notStarted)
    for sentinel in liveSentinels.values {
      XCTAssertFalse(payloadJSON.contains(sentinel), sentinel)
    }

    let payloadObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)) as? [String: Any]
    )
    let sshContext = try XCTUnwrap(payloadObject["sshTerminalContext"] as? [String: Any])
    XCTAssertEqual(
      Set(sshContext.keys),
      [
        "launchIdentity",
        "resolvedDisplayLabel",
        "requestedRemoteCWD",
        "titleMetadata",
        "startupIntent",
      ]
    )
    for liveKey in [
      "connectionState",
      "processState",
      "generation",
      "processID",
      "exitReport",
      "terminalBytes",
      "promptState",
      "trustState",
      "authenticationState",
      "remoteCapabilitySessionID",
      "remoteCapabilityState",
      "remoteCapabilityDiagnostic",
      "remoteCapabilitySummary",
      "helperVersion",
      "helperPath",
      "manifestDigest",
      "socketPath",
      "requests",
      "frames",
      "challenge",
      "sessionSecret",
      "registrations",
      "reportedRemoteCWD",
      "environment",
      "credentialLinks",
    ] {
      XCTAssertNil(sshContext[liveKey], liveKey)
    }

    var restorationObject = payloadObject
    var restorationContext = sshContext
    for (key, sentinel) in liveSentinels where key != "remoteCapabilitySessionID" {
      restorationContext[key] = sentinel
    }
    restorationContext["remoteCapabilitySessionID"] = liveSentinels["remoteCapabilitySessionID"]
    restorationContext["reportedRemoteCWD"] = [
      "authority": "SSH_REMOTE_CAPABILITY_LIVE_REPORTED_AUTHORITY_SENTINEL",
      "path": "SSH_REMOTE_CAPABILITY_LIVE_REPORTED_PATH_SENTINEL",
      "trust": "reported",
    ]
    let remoteCWDLegacySentinels = [
      "channel": "SSH_REMOTE_CWD_LEGACY_CHANNEL_SENTINEL",
      "locator": "SSH_REMOTE_CWD_LEGACY_LOCATOR_SENTINEL",
      "reporter": "SSH_REMOTE_CWD_LEGACY_REPORTER_SENTINEL",
      "sequence": "SSH_REMOTE_CWD_LEGACY_SEQUENCE_SENTINEL",
      "capability": "SSH_REMOTE_CWD_LEGACY_CAPABILITY_SENTINEL",
      "session": "SSH_REMOTE_CWD_LEGACY_SESSION_SENTINEL",
      "ingress": "SSH_REMOTE_CWD_LEGACY_INGRESS_SENTINEL",
      "availability": "SSH_REMOTE_CWD_LEGACY_AVAILABILITY_SENTINEL",
      "validation": "SSH_REMOTE_CWD_LEGACY_VALIDATION_SENTINEL",
      "frame": "SSH_REMOTE_CWD_LEGACY_FRAME_SENTINEL",
      "payload": "SSH_REMOTE_CWD_LEGACY_PAYLOAD_SENTINEL",
    ]
    for (key, sentinel) in remoteCWDLegacySentinels {
      restorationContext[key] = sentinel
    }
    restorationObject["sshTerminalContext"] = restorationContext
    let restorationData = try JSONSerialization.data(withJSONObject: restorationObject)
    let restoredPayload = try sshProjectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: restorationData
    )
    let restoredJSON = String(decoding: try JSONEncoder().encode(restoredPayload), as: UTF8.self)
    for sentinel in Array(liveSentinels.values) + Array(remoteCWDLegacySentinels.values) + [
      "SSH_REMOTE_CAPABILITY_LIVE_REPORTED_AUTHORITY_SENTINEL",
      "SSH_REMOTE_CAPABILITY_LIVE_REPORTED_PATH_SENTINEL",
    ] {
      XCTAssertFalse(restoredJSON.contains(sentinel), sentinel)
    }
  }

  func testProjectionRoundTripsExactStaticProfileLaunchIdentityOnly() throws {
    let profileID = try XCTUnwrap(
      UUID(uuidString: "A6C24E85-1D43-4B74-915E-2C8993F9A103")
    )
    let credentialID = try XCTUnwrap(
      UUID(uuidString: "5BF10DAB-C605-4D69-85A9-F11B034008EB")
    )
    let sourceID = "/Users/example/.ssh/config"
    let profile = try SSHProfile(
      id: profileID,
      profileRevision: 7,
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/prod")],
      supportedOptions: try SSHProfileOptions(identitiesOnly: .yes),
      credentialLinks: [
        SSHProfileCredentialLink(
          purpose: .loginPassword, credentialID: SSHCredentialID(credentialID))
      ],
      tags: ["critical"],
      isFavorite: true,
      sourceProvenance: try SSHProfileSourceProvenance(
        sourceID: sourceID,
        hostSelector: "prod",
        declaration: SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 4),
        importerVersion: 1
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2),
      lastSuccessfulConnectionAt: Date(timeIntervalSince1970: 3)
    )
    let expectedIdentity = try SSHPaneLaunchIdentity(profile: profile)
    let context = SSHTerminalPaneContext(
      launchIdentity: expectedIdentity,
      resolvedDisplayLabel: "Production",
      requestedRemoteCWD: RemoteLocation(
        authority: "prod.example.com",
        path: "/srv/app",
        trust: .requested
      ),
      processState: .running,
      titleMetadata: TerminalTitleMetadata(programTitle: "ssh prod.example.com")
    )
    let store = sshProjectionStore(
      pane: PaneContentRecord(
        id: "pane-ssh-profile",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: context,
        fallbackTitle: "Production"
      ),
      slotID: "slot-ssh-profile"
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 4)
    )
    let payloadJSON = try XCTUnwrap(snapshot.paneTabs.first?.payload)
    let payload = try sshProjectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(payloadJSON.utf8)
    )

    XCTAssertEqual(payload.version, 1)
    XCTAssertEqual(payload.sshTerminalContext?.launchIdentity, expectedIdentity)
    XCTAssertEqual(payload.sshTerminalContext?.launchIdentity.displayLabel, profile.displayName)
    for excludedKey in [
      "credentialLinks",
      "tags",
      "isFavorite",
      "sourceProvenance",
      "lastSuccessfulConnectionAt",
    ] {
      XCTAssertFalse(payloadJSON.contains(excludedKey), excludedKey)
    }
    XCTAssertFalse(payloadJSON.contains("createdAt\":1"))
    XCTAssertFalse(payloadJSON.contains("updatedAt\":2"))
  }
}

@MainActor
private func sshProjectionStore(
  pane: PaneContentRecord,
  slotID: PaneSlotID
) -> WorkspaceTabStore {
  let now = Date(timeIntervalSince1970: 1)
  let tabID = WorkspaceTabID("tab-ssh")
  let slot = PaneSlotRecord(
    id: slotID,
    contentIDs: [pane.id],
    selectedContentID: pane.id,
    createdAt: now,
    updatedAt: now
  )
  let tab = WorkspaceTabRecord(
    id: tabID,
    displayIndex: 1,
    fallbackTitle: "SSH",
    layoutState: WorkspaceTabLayoutState(
      root: .leaf(slotID: slotID),
      selectedSlotID: slotID,
      slotRecords: [slot]
    ),
    paneContents: [pane],
    focusState: WorkspaceTabFocusState(
      selectedPaneContentID: pane.id,
      lastFocusedTerminalLikePaneContentID: pane.id,
      focusHistory: [pane.id]
    ),
    createdAt: now,
    updatedAt: now
  )
  return WorkspaceTabStore(
    restoredTabs: [tab],
    selectedTabID: tabID,
    defaultTerminalCWD: "/repo"
  )
}

@MainActor
private func sshProjectionDecoder() -> JSONDecoder {
  SessionRestoreRowDecoder.makeDecoder()
}
