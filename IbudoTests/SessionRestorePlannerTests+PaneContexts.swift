import CoreGraphics
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension SessionRestorePlannerTests {
  func testPlannerRestoresValidSSHTerminalContextAsSSHPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-ssh")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: paneID,
          focusHistory: [paneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .sshTerminal,
          generatedTitle: "ssh prod",
          lastProgramTitle: "ssh prod",
          terminalContext: nil,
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
          )
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-ssh"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .sshTerminal)
    XCTAssertNil(pane.terminalContext)
    guard case .profile(_, _, let snapshot) = pane.sshTerminalContext?.launchIdentity else {
      XCTFail("Expected restored SSH profile identity")
      return
    }
    XCTAssertEqual(snapshot.address, "prod")
    XCTAssertEqual(pane.sshTerminalContext?.requestedRemoteCWD?.path, "/srv/app")
    XCTAssertNil(pane.sshTerminalContext?.reportedRemoteCWD)
    XCTAssertNil(pane.sshTerminalContext?.remoteCapabilitySessionID)
    XCTAssertEqual(pane.sshTerminalContext?.remoteCapabilityState, .notStarted)
    XCTAssertEqual(pane.sshTerminalContext?.processState, .notStarted)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertEqual(plan.restoredSSHTerminalPaneIDs.map(\.rawValue), [paneID.rawValue])
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
  }

  func testPlannerRestoresValidFilePreviewContextAsPreviewPaneWithoutLaunchCandidate() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-preview")
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/repo/docs/../README.md", rootPath: "/repo"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 4, column: 2, verticalOffset: 18),
      selection: FilePreviewSelection(start: 3, end: 8),
      metadata: FilePreviewPersistedMetadata(
        displayName: "README.md",
        detectedType: .missing,
        byteCount: 42,
        contentTypeIdentifier: "public.plain-text"
      )
    )
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: nil,
          focusHistory: [paneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .filePreview,
          generatedTitle: "README.md",
          terminalContext: nil,
          filePreviewContext: context
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-preview"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .filePreview)
    XCTAssertEqual(pane.filePreviewContext, context)
    XCTAssertNil(pane.terminalContext)
    XCTAssertNil(pane.sshTerminalContext)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
  }

  func testPlannerRestoresValidBrowserContextAsBrowserPaneWithoutLaunchCandidate() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: nil,
          focusHistory: [paneID]
        )
      ],
      panes: [
        browserPanePayload(
          id: paneID,
          tabID: tabID,
          browserContext: [
            "currentURL": "https://example.com/docs",
            "profileID": "work",
            "title": "Example Docs",
            "lastCommittedURL": "https://example.com/home",
          ]
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.currentURL?.absoluteString, "https://example.com/docs")
    XCTAssertEqual(pane.browserContext?.profileID.rawValue, "work")
    XCTAssertEqual(pane.browserContext?.title, "Example Docs")
    XCTAssertEqual(
      pane.browserContext?.lastCommittedURL?.absoluteString,
      "https://example.com/home"
    )
    XCTAssertNil(pane.terminalContext)
    XCTAssertNil(pane.sshTerminalContext)
    XCTAssertNil(pane.filePreviewContext)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_pane_kind" })
  }

  func testPlannerRestoresTypedChangesPaneContext() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let changesContext = ChangesPaneContext(
      repoRoot: "/repo/../repo",
      sourceWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      sourceWorkspaceTabID: "tab-a",
      sourcePaneContentID: "pane-terminal",
      selectedFile: "Package.swift"
    )
    let rows = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-changes")],
      panes: [
        changesPanePayload(
          id: "pane-changes",
          tabID: "tab-a",
          changesContext: changesContext
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-changes"], slotIDs: ["slot-changes"])
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, PaneKind.diff)
    XCTAssertEqual(pane.changesContext, changesContext)
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertFalse(plan.warnings.contains { $0.recordID == "pane-changes" })
  }

  func testPlannerRestoresAPreRenameChangesRowAsADiffPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let context = ChangesPaneContext(
      repoRoot: "/repo",
      sourceWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      sourceWorkspaceTabID: "tab-a",
      sourcePaneContentID: "pane-terminal",
      selectedFile: "Package.swift"
    )
    var rows = try SessionRestoreFixture.legacyFlatRows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-changes")],
      panes: [changesPanePayload(id: "pane-changes", tabID: "tab-a", changesContext: context)],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-changes"], slotIDs: ["slot-changes"])
      ]
    )
    rows.paneTabs[0] = try changesPaneRow(
      id: "pane-changes", tabID: "tab-a",
      changesContextValue: JSONSerialization.jsonObject(with: JSONEncoder().encode(context)),
      kind: "changes", contextKey: "changesContext")

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .diff)
    XCTAssertEqual(pane.changesContext, context)
    XCTAssertFalse(plan.warnings.contains { $0.recordID == "pane-changes" })
    let payload = try JSONDecoder().decode(
      SessionPanePayloadV1.self, from: Data(rows.paneTabs[0].payload.utf8))
    let reencoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
    XCTAssertNotNil(reencoded["diffContext"])
    XCTAssertNil(reencoded["changesContext"])

    // Local view state saved before the rename keeps Diff panes under "changes".
    var state = SessionViewStateRows.extract(rows)
    state.changes["pane-changes"]?.selectedFile = "Sources/App.swift"
    var stateObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
    XCTAssertNotNil(stateObject["diff"])
    stateObject["changes"] = stateObject.removeValue(forKey: "diff")
    let legacyState = try JSONDecoder().decode(
      SessionViewState.self, from: JSONSerialization.data(withJSONObject: stateObject))
    let overlaid = try planner.plan(
      from: SessionViewStateRows.overlay(legacyState, on: rows), restoreOnStartup: .lastSession)
    XCTAssertEqual(
      try XCTUnwrap(restoredWorkspace(overlaid).tabs[0].paneContents.first).changesContext?.selectedFile,
      "Sources/App.swift")
  }

  func testPlannerDoesNotInventChangesContextForMissingNullOrLegacyEmptyPayloads() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    for payloadValue in [Optional<Any>.none, NSNull(), [:]] {
      var rows = try SessionRestoreFixture.legacyFlatRows(
        selectedTabID: "tab-a",
        tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-changes")],
        panes: [
          SessionRestoreFixture.panePayload(
            id: "pane-changes",
            tabID: "tab-a",
            kind: .diff,
            generatedTitle: "Changes 1",
            terminalContext: nil
          )
        ],
        layouts: [
          SessionRestoreFixture.layoutPayload(
            tabID: "tab-a", paneIDs: ["pane-changes"], slotIDs: ["slot-changes"])
        ]
      )
      rows.paneTabs[0] = try changesPaneRow(
        id: "pane-changes",
        tabID: "tab-a",
        changesContextValue: payloadValue
      )

      let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

      XCTAssertEqual(try restoredWorkspace(plan).tabs[0].paneContents.map(\.kind), [.terminal])
      XCTAssertTrue(plan.warnings.contains { $0.code == "missing_diff_context" })
      XCTAssertTrue(
        try restoredWorkspace(plan).tabs[0].paneContents.allSatisfy { $0.changesContext == nil })
    }
  }

  func testPlannerKeepsInvalidBrowserContextFirstClassWithoutDefaultProfileFallback() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        browserPanePayload(
          id: paneID,
          tabID: tabID,
          browserContext: [
            "currentURL": "https://example.com/docs",
            "profileID": "",
          ]
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.id, paneID)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertNil(pane.terminalContext)
    XCTAssertNil(pane.browserContext?.currentURL)
    XCTAssertNotEqual(pane.browserContext?.profileID.rawValue, BrowserProfileID.default.rawValue)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "invalid_browser_context")
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_browser_context" })
    XCTAssertFalse(plan.warnings.contains { $0.code == "missing_restorable_panes" })
  }

  func testPlannerRestoresAboutBlankBrowserContextAsEmptyBrowserPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        browserPanePayload(
          id: paneID,
          tabID: tabID,
          browserContext: [
            "currentURL": "about:blank",
            "profileID": "default",
          ]
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.currentURL?.absoluteString, "about:blank")
    XCTAssertEqual(pane.browserContext?.profileID, .default)
    XCTAssertNil(pane.browserContext?.lastError)
    XCTAssertFalse(plan.warnings.contains { $0.code == "unsupported_browser_url" })
  }

  func testPlannerRestoresBrowserContextWithoutURLAsEmptyBrowserPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let row = try rawBrowserPaneRow(
      id: paneID, tabID: tabID, browserContext: ["profileID": "default"])
    let payload = try SessionRestoreRowDecoder.makeDecoder().decode(
      SessionPanePayloadV1.self, from: Data(row.payload.utf8))
    XCTAssertEqual(payload.browserContext?.droppedCurrentURL, false)
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [row]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertNil(pane.browserContext?.currentURL)
    XCTAssertNil(pane.browserContext?.lastError)
    XCTAssertFalse(plan.warnings.contains { $0.code == "invalid_browser_context" })
  }

  func testPlannerNormalizesHostLikeRestoredBrowserURLs() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: paneID,
        tabID: tabID,
        browserContext: [
          "currentURL": "example.com/docs",
          "profileID": "default",
          "lastCommittedURL": "example.com/home",
        ]
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.currentURL?.absoluteString, "https://example.com/docs")
    XCTAssertEqual(
      pane.browserContext?.lastCommittedURL?.absoluteString,
      "https://example.com/home"
    )
    XCTAssertNil(pane.browserContext?.lastError)
  }

  func testPlannerKeepsMalformedBrowserContextFirstClassWithSpecificWarning() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: paneID,
        tabID: tabID,
        browserContext: "not-an-object"
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "malformed_browser_context")
    XCTAssertTrue(plan.warnings.contains { $0.code == "malformed_browser_context" })
    XCTAssertFalse(plan.warnings.contains { $0.code == "missing_browser_context" })
  }

  func testPlannerOmitsUnsafeRestoredBrowserLastCommittedURLs() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let unsafePaneID = PaneContentID("pane-unsafe-browser")
    let overlongPaneID = PaneContentID("pane-overlong-browser")
    let overlongURL = "https://example.com/" + String(repeating: "a", count: 2_100)
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: unsafePaneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [unsafePaneID, overlongPaneID],
          slotIDs: ["slot-unsafe-browser", "slot-overlong-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: unsafePaneID,
        tabID: tabID,
        browserContext: [
          "currentURL": "https://example.com/docs",
          "profileID": "default",
          "lastCommittedURL": "javascript:alert(1)",
        ]
      ),
      try rawBrowserPaneRow(
        id: overlongPaneID,
        tabID: tabID,
        browserContext: [
          "currentURL": "https://example.com/docs",
          "profileID": "default",
          "lastCommittedURL": overlongURL,
        ]
      ),
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let panes = try restoredWorkspace(plan).tabs[0].paneContents
    XCTAssertEqual(panes.count, 2)
    XCTAssertTrue(panes.allSatisfy { $0.kind == .browser })
    XCTAssertTrue(panes.allSatisfy { $0.browserContext?.lastCommittedURL == nil })
    XCTAssertTrue(panes.allSatisfy { $0.browserContext?.lastError == nil })
  }

  func testPlannerKeepsOverlongBrowserCurrentURLAsRecoverableFailure() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    let overlongURL = "https://example.com/" + String(repeating: "a", count: 2_100)
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-browser"]
        )
      ]
    )
    rows.paneTabs = [
      try rawBrowserPaneRow(
        id: paneID,
        tabID: tabID,
        browserContext: [
          "currentURL": overlongURL,
          "profileID": "default",
        ]
      )
    ]

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .browser)
    XCTAssertNil(pane.browserContext?.currentURL)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "invalid_browser_context")
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_browser_context" })
  }

  func testPlannerRejectsDroppedBrowserCurrentURLAfterRoundTrip() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-browser")
    var payload = try browserPanePayload(
      id: paneID, tabID: tabID, browserContext: ["profileID": "default"])
    let overlongURL = try XCTUnwrap(
      URL(string: "https://example.com/" + String(repeating: "a", count: 2_048)))
    payload.browserContext = SessionBrowserPaneContextPayloadV1(
      currentURL: overlongURL, profileID: "default", title: nil, lastCommittedURL: nil)
    XCTAssertEqual(payload.browserContext?.droppedCurrentURL, true)

    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [payload],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID, paneIDs: [paneID], slotIDs: ["slot-browser"])
      ]
    )
    let row = try XCTUnwrap(rows.paneTabs.first)
    let decoded = try SessionRestoreRowDecoder.makeDecoder().decode(
      SessionPanePayloadV1.self, from: Data(row.payload.utf8))
    XCTAssertEqual(decoded.browserContext?.droppedCurrentURL, true)

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)
    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.browserContext?.lastError?.code, "invalid_browser_context")
  }

  func testPlannerBoundsRestoredFilePreviewMetadata() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-preview")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .filePreview,
          generatedTitle: "README.md",
          terminalContext: nil,
          filePreviewContext: FilePreviewPaneContext(
            location: try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo"),
            metadata: FilePreviewPersistedMetadata(
              displayName: String(repeating: "d", count: 1_000),
              detectedType: .text,
              byteCount: 12,
              contentTypeIdentifier: String(repeating: "u", count: 1_000)
            )
          )
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-preview"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let metadata = try XCTUnwrap(
      restoredWorkspace(plan).tabs[0].paneContents[0].filePreviewContext?.metadata
    )
    XCTAssertLessThanOrEqual(metadata.displayName.count, 256)
    XCTAssertLessThanOrEqual(try XCTUnwrap(metadata.contentTypeIdentifier).count, 128)
    XCTAssertEqual(metadata.detectedType, .text)
    XCTAssertEqual(metadata.byteCount, 12)
  }

  func testPlannerPrunesFilePreviewWithoutRequiredContext() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-preview")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          kind: .filePreview,
          generatedTitle: "README.md",
          terminalContext: nil
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-preview"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    XCTAssertEqual(
      try restoredWorkspace(plan).tabs[0].paneContents.map(\.id.rawValue),
      ["recovered-pane-tab-a"]
    )
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_file_preview_context" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_restorable_panes" })
  }

  func testPlannerKeepsInvalidSSHTerminalContextFirstClassWithoutLocalFallback() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let missingContextPaneID = PaneContentID("pane-ssh-missing")
    let invalidContextPaneID = PaneContentID("pane-ssh-invalid")
    var rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: missingContextPaneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: missingContextPaneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: nil
        ),
        SessionRestoreFixture.panePayload(
          id: invalidContextPaneID,
          tabID: tabID,
          kind: .sshTerminal,
          terminalContext: nil,
          sshTerminalContext: SessionRestoreFixture.sshTerminalContext(rawHost: "invalid.example")
        ),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [missingContextPaneID, invalidContextPaneID],
          slotIDs: ["slot-missing", "slot-invalid"]
        )
      ]
    )

    let row = rows.paneTabs[1]
    rows.paneTabs[1] = SessionPaneTabRow(
      id: row.id, workspaceTabID: row.workspaceTabID, position: row.position,
      kind: row.kind,
      payload: row.payload.replacingOccurrences(of: "invalid.example", with: "-bad"),
      updatedAt: row.updatedAt)

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let panes = try restoredWorkspace(plan).tabs[0].paneContents
    XCTAssertEqual(panes.map(\.kind), [.sshTerminal, .sshTerminal])
    XCTAssertEqual(panes.map(\.terminalContext), [nil, nil])
    XCTAssertTrue(plan.restoredTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_ssh_terminal_context" })
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_ssh_terminal_context" })
  }

  func testPlannerDoesNotUpgradeLocalTerminalWithSSHEvidence() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-local")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: tabID, focusedPaneID: paneID)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          generatedTitle: "ssh prod",
          lastProgramTitle: "ssh prod",
          terminalContext: SessionRestoreFixture.terminalContext(programTitle: "ssh prod")
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-local"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .terminal)
    XCTAssertNotNil(pane.terminalContext)
    XCTAssertNil(pane.sshTerminalContext)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), [paneID.rawValue])
    XCTAssertTrue(plan.restoredSSHTerminalPaneIDs.isEmpty)
  }

  func testPlannerDoesNotUpgradeLocalTerminalWithFilePathTitleIntoPreviewPane() throws {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-terminal")
    let rows = try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          focusedPaneID: paneID,
          lastFocusedTerminalLikePaneID: paneID,
          focusHistory: [paneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneID,
          tabID: tabID,
          generatedTitle: "/repo/README.md",
          lastProgramTitle: "/repo/README.md",
          terminalContext: SessionRestoreFixture.terminalContext(programTitle: "/repo/README.md")
        )
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [paneID],
          slotIDs: ["slot-terminal"]
        )
      ]
    )

    let plan = try planner.plan(from: rows, restoreOnStartup: .lastSession)

    let pane = try XCTUnwrap(restoredWorkspace(plan).tabs[0].paneContents.first)
    XCTAssertEqual(pane.kind, .terminal)
    XCTAssertNotNil(pane.terminalContext)
    XCTAssertNil(pane.filePreviewContext)
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), [paneID.rawValue])
  }

  private func browserPanePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: [String: Any]
  ) throws -> SessionPanePayloadV1 {
    let browserPayloadData = try rawBrowserPanePayloadData(
      id: id,
      tabID: tabID,
      browserContext: browserContext
    )
    return try JSONDecoder().decode(SessionPanePayloadV1.self, from: browserPayloadData)
  }

  private func rawBrowserPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: Any
  ) throws -> SessionPaneTabRow {
    let payloadData = try rawBrowserPanePayloadData(
      id: id,
      tabID: tabID,
      browserContext: browserContext
    )
    return SessionPaneTabRow(
      id: id.rawValue,
      workspaceTabID: tabID.rawValue,
      position: 1,
      kind: PaneKind.browser.rawValue,
      payload: String(decoding: payloadData, as: UTF8.self),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func changesPanePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    changesContext: ChangesPaneContext
  ) -> SessionPanePayloadV1 {
    SessionPanePayloadV1(
      version: 1,
      workspaceTabID: tabID.rawValue,
      paneContentID: id.rawValue,
      kind: PaneKind.diff.rawValue,
      generatedTitle: "Changes 1",
      lastProgramTitle: nil,
      terminalContext: nil,
      sshTerminalContext: nil,
      sanitizedEnvironmentOverrides: [:],
      browserContext: nil,
      filePreviewContext: nil,
      changesContext: changesContext,
      capturedPanelContext: nil,
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func changesPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    changesContext: ChangesPaneContext
  ) throws -> SessionPaneTabRow {
    try changesPaneRow(
      id: id,
      tabID: tabID,
      changesContextValue: JSONSerialization.jsonObject(
        with: JSONEncoder().encode(changesContext)
      )
    )
  }

  private func changesPaneRow(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    changesContextValue: Any?,
    kind: String = PaneKind.diff.rawValue,
    contextKey: String = "diffContext"
  ) throws -> SessionPaneTabRow {
    let payload = SessionRestoreFixture.panePayload(
      id: id,
      tabID: tabID,
      kind: .diff,
      generatedTitle: "Changes 1",
      terminalContext: nil
    )
    let data = try JSONEncoder().encode(payload)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["kind"] = kind
    object.removeValue(forKey: "diffContext")
    if let changesContextValue {
      object[contextKey] = changesContextValue
    }
    let payloadData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return SessionPaneTabRow(
      id: id.rawValue,
      workspaceTabID: tabID.rawValue,
      position: 1,
      kind: kind,
      payload: String(decoding: payloadData, as: UTF8.self),
      updatedAt: SessionRestoreFixture.now
    )
  }

  private func rawBrowserPanePayloadData(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    browserContext: Any
  ) throws -> Data {
    let payload = SessionRestoreFixture.panePayload(
      id: id,
      tabID: tabID,
      kind: .browser,
      generatedTitle: "Browser 1",
      terminalContext: nil
    )
    let data = try JSONEncoder().encode(payload)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["browserContext"] = browserContext
    return try JSONSerialization.data(withJSONObject: object)
  }

}
