import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
extension SessionRestorePlannerTests {
  func testPlannerResetsEveryLegacySSHConnectionStateToFreshNotStartedManualIdentity() throws {
    for legacyState in ["idle", "connecting", "connected", "disconnected", "failed"] {
      let tabID = WorkspaceTabID("tab-\(legacyState)")
      let paneID = PaneContentID("pane-\(legacyState)")
      var rows = try SessionRestoreFixture.rows(
        tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
        panes: [],
        layouts: [
          SessionRestoreFixture.layoutPayload(
            tabID: tabID,
            paneIDs: [paneID],
            slotIDs: ["slot-\(legacyState)"]
          )
        ]
      )
      rows.paneTabs = [
        try sshPaneRow(
          id: paneID,
          tabID: tabID,
          contextValue: [
            "hostIntent": ["rawHost": "prod-\(legacyState)"],
            "resolvedDisplayLabel": "Production",
            "connectionState": legacyState,
            "processState": "running",
            "generation": "legacy-generation",
            "processID": 42,
            "reportedRemoteCWD": [
              "scheme": "ssh",
              "authority": "prod",
              "path": "/reported",
              "trust": "reported",
            ],
            "remoteCapabilitySessionID": "legacy-session",
            "remoteCapabilityState": "unavailable",
          ]
        )
      ]

      let plan = try SessionRestorePlanner(defaultTerminalCWD: "/Users/example").plan(
        from: rows,
        restoreOnStartup: .lastSession
      )
      let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)

      XCTAssertEqual(
        pane.sshTerminalContext?.launchIdentity,
        .manual(SSHHostIntent(rawHost: "prod-\(legacyState)")),
        legacyState
      )
      XCTAssertEqual(pane.sshTerminalContext?.processState, .notStarted, legacyState)
      XCTAssertNil(pane.sshTerminalContext?.reportedRemoteCWD, legacyState)
      XCTAssertNil(pane.sshTerminalContext?.remoteCapabilitySessionID, legacyState)
      XCTAssertEqual(pane.sshTerminalContext?.remoteCapabilityState, .notStarted, legacyState)
      XCTAssertEqual(plan.restoredSSHTerminalPaneIDs, [paneID], legacyState)
    }
  }

  func testPlannerUsesSavedProfileSnapshotWithoutCurrentProfileLookupOrReplacement() throws {
    let profileID = try XCTUnwrap(
      UUID(uuidString: "A6C24E85-1D43-4B74-915E-2C8993F9A103")
    )
    let savedProfile = try SSHProfile(
      id: profileID,
      profileRevision: 4,
      displayName: "Saved",
      address: "saved.example.com",
      username: "deploy",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/saved")],
      supportedOptions: try SSHProfileOptions(identitiesOnly: .yes),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let editedProfile = try SSHProfile(
      id: profileID,
      profileRevision: 5,
      displayName: "Edited",
      address: "edited.example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 3)
    )
    let savedIdentity = try SSHPaneLaunchIdentity(profile: savedProfile)
    let currentIdentity = try SSHPaneLaunchIdentity(profile: editedProfile)
    let tabID = WorkspaceTabID("tab-profile")
    let paneID = PaneContentID("pane-profile")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: SSHTerminalPaneContext(
            launchIdentity: savedIdentity,
            resolvedDisplayLabel: "Saved"
          )
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-profile"]
        )
      ]
    )

    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/Users/example").plan(
      from: rows,
      restoreOnStartup: .lastSession
    )
    let restoredIdentity = try XCTUnwrap(
      restoredWorkspace(plan).tabs[0].paneContents[0].sshTerminalContext?.launchIdentity
    )

    XCTAssertEqual(restoredIdentity, savedIdentity)
    XCTAssertNotEqual(restoredIdentity, currentIdentity)
    XCTAssertEqual(
      try SSHArgvBuilder().buildInvocation(for: restoredIdentity).arguments,
      [
        "-F", "/dev/null",
        "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=5",
        "-l", "deploy",
        "-p", "2222",
        "-i", "~/.ssh/saved",
        "-o", "SendEnv=LC_CTYPE",
        "-o", "IdentitiesOnly=yes",
        "-o", "SendEnv=IBUDO_REMOTE_CWD_CHANNEL",
        "saved.example.com",
      ]
    )
  }

  func testPlannerKeepsMalformedManualAndProfileIdentitiesAsInvalidSSHPanes() throws {
    let tabID = WorkspaceTabID("tab-invalid-identities")
    let manualPaneID = PaneContentID("pane-invalid-manual")
    let profilePaneID = PaneContentID("pane-invalid-profile")
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: manualPaneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [manualPaneID, profilePaneID],
          slotIDs: ["slot-invalid-manual", "slot-invalid-profile"]
        )
      ]
    )
    rows.paneTabs = [
      try sshPaneRow(
        id: manualPaneID,
        tabID: tabID,
        position: 1,
        contextValue: [
          "launchIdentity": [
            "kind": "manual"
          ],
          "resolvedDisplayLabel": "Invalid manual",
        ]
      ),
      try sshPaneRow(
        id: profilePaneID,
        tabID: tabID,
        position: 2,
        contextValue: [
          "launchIdentity": [
            "kind": "profile",
            "profileID": "A6C24E85-1D43-4B74-915E-2C8993F9A103",
            "profileRevision": 1,
            "snapshot": [
              "address": "-invalid.example.com",
              "port": 22,
              "authenticationMode": "agent_or_default",
              "identityFileReferences": [],
              "supportedOptions": [:],
            ],
          ],
          "resolvedDisplayLabel": "Invalid profile",
        ]
      ),
    ]

    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/Users/example").plan(
      from: rows,
      restoreOnStartup: .lastSession
    )
    let panes = try restoredWorkspace(plan).tabs[0].paneContents

    XCTAssertEqual(panes.map(\.id), [manualPaneID, profilePaneID])
    XCTAssertEqual(panes.map(\.kind), [.sshTerminal, .sshTerminal])
    XCTAssertTrue(panes.allSatisfy { $0.sshTerminalContext == nil })
    XCTAssertTrue(panes.allSatisfy { $0.terminalContext == nil })
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertEqual(
      plan.warnings.filter { $0.code == "invalid_ssh_terminal_context" }.count,
      2
    )
    XCTAssertFalse(plan.warnings.contains { $0.code == "invalid_json" })
  }

  private func sshPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    position: Int = 1,
    contextValue: Any
  ) throws -> SessionPaneTabRow {
    let base = SessionRestoreFixture.panePayload(
      id: id,
      tabID: tabID,
      kind: .sshTerminal,
      terminalContext: nil
    )
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any]
    )
    object["sshTerminalContext"] = contextValue
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return SessionPaneTabRow(
      id: id.rawValue,
      workspaceTabID: tabID.rawValue,
      position: position,
      kind: PaneKind.sshTerminal.rawValue,
      payload: String(decoding: data, as: UTF8.self),
      updatedAt: SessionRestoreFixture.now
    )
  }
}
