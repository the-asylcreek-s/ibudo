import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
extension SessionSnapshotProjectionTests {
  func testProjectionPersistsSSHTerminalContextSeparatelyFromLocalTerminalContext() throws {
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
          remoteCapabilitySessionID: "old-session",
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
    guard case .manual(let hostIntent) = payload.sshTerminalContext?.launchIdentity else {
      XCTFail("Expected persisted manual SSH launch identity")
      return
    }
    XCTAssertEqual(hostIntent.rawHost, "prod")
    XCTAssertEqual(payload.sshTerminalContext?.requestedRemoteCWD?.path, "/srv/app")
    XCTAssertNil(payload.sshTerminalContext?.reportedRemoteCWD)
    XCTAssertNil(payload.sshTerminalContext?.remoteCapabilitySessionID)
    XCTAssertEqual(payload.sshTerminalContext?.remoteCapabilityState, .notStarted)
    XCTAssertEqual(payload.sshTerminalContext?.processState, .notStarted)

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
      "reportedRemoteCWD",
      "environment",
      "credentialLinks",
    ] {
      XCTAssertNil(sshContext[liveKey], liveKey)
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
    for excludedKey in [
      "displayName",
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
