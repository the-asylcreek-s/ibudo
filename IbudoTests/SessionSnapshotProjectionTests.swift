import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionSnapshotProjectionTests: XCTestCase {
  func testProjectionWritesFullWorkspaceStoreSnapshot() throws {
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo",
      now: Date(timeIntervalSince1970: 10)
    )
    let baseTabID = workspaceStore.selectedTabStore.selectedTabID.rawValue
    _ = workspaceStore.createWorkspace(name: "Feature", now: Date(timeIntervalSince1970: 20))
    _ = workspaceStore.selectedTabStore.createTab(now: Date(timeIntervalSince1970: 21))
    _ = workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: workspaceStore,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 30)
    )

    XCTAssertEqual(snapshot.windows.map(\.id), ["main-window"])
    XCTAssertEqual(snapshot.windows.map(\.selectedWorkspaceID), ["base"])
    XCTAssertEqual(snapshot.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(snapshot.workspaces.map(\.position), [1, 2])
    XCTAssertEqual(
      snapshot.workspaceTabs.map(\.workspaceID), ["base", "workspace-1", "workspace-1"])
    XCTAssertEqual(snapshot.workspaceTabs.map(\.id), [baseTabID, "tab-2", "tab-3"])
    XCTAssertEqual(snapshot.paneTabs.map(\.workspaceTabID), [baseTabID, "tab-2", "tab-3"])
    XCTAssertEqual(snapshot.layoutSnapshots.map(\.workspaceTabID), [baseTabID, "tab-2", "tab-3"])

    let workspacePayloads = try snapshot.workspaces.map {
      try projectionDecoder().decode(
        SessionWorkspacePayloadV1.self,
        from: Data($0.payload.utf8)
      )
    }
    XCTAssertEqual(workspacePayloads.map(\.name), ["base", "Feature"])
    XCTAssertEqual(workspacePayloads.map(\.isDefault), [true, false])
    XCTAssertEqual(workspacePayloads.map(\.selectedWorkspaceTabID), [baseTabID, "tab-3"])
    XCTAssertEqual(
      workspacePayloads.map(\.createdAt),
      [
        Date(timeIntervalSince1970: 10),
        Date(timeIntervalSince1970: 20),
      ])
    XCTAssertEqual(
      workspacePayloads.map(\.updatedAt),
      [
        Date(timeIntervalSince1970: 10),
        Date(timeIntervalSince1970: 20),
      ])
  }

  func testProjectionWritesOnlyLayoutReferencedPanes() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertEqual(snapshot.windows.map(\.id), ["main-window"])
    XCTAssertEqual(
      snapshot.windows.map(\.selectedWorkspaceID),
      [WorkspaceStore.defaultWorkspaceID.rawValue]
    )
    XCTAssertEqual(snapshot.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID.rawValue])
    XCTAssertEqual(snapshot.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertEqual(
      snapshot.workspaceTabs.map(\.workspaceID),
      [WorkspaceStore.defaultWorkspaceID.rawValue]
    )
    XCTAssertEqual(snapshot.paneTabs.map(\.id), ["pane-1"])
    XCTAssertEqual(snapshot.layoutSnapshots.map(\.workspaceTabID), ["tab-1"])
    XCTAssertEqual(snapshot.layoutSnapshots.first?.layoutVersion, 1)
  }

  func testProjectionDoesNotPersistComposerDraftOrMaximizedPane() throws {
    let store = WorkspaceTabStore.restoredFixtureWithComposerDraftAndMaximizedPane()
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let payloadData = Data(try XCTUnwrap(snapshot.workspaceTabs.first?.payload).utf8)
    let payloadObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
    )

    XCTAssertEqual(
      Set(payloadObject.keys),
      [
        "version",
        "workspaceID",
        "workspaceTabID",
        "generatedTitle",
        "lastProgramTitle",
        "selectedPaneContentID",
        "lastFocusedTerminalLikePaneContentID",
        "focusHistory",
        "sidebarState",
        "createdAt",
        "updatedAt",
      ]
    )
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("draft should not persist"))
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("composerDraft"))
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("composerState"))
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("presentation"))
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("drawerState"))
    XCTAssertFalse(snapshot.workspaceTabs[0].payload.contains("maximizedPaneContentID"))
  }

  func testProjectionPersistsOnlySidebarStateForFilesPanel() throws {
    let store = WorkspaceTabStore.restoredFixture(
      sidebarState: RightSidebarTabState(
        activeMode: .files,
        isVisible: true,
        modeWidths: [.files: 260, .git: 320]
      )
    )
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let payload = try XCTUnwrap(snapshot.workspaceTabs.first?.payload)
    let payloadData = Data(payload.utf8)
    let payloadObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
    )
    XCTAssertEqual(
      Set(payloadObject.keys),
      [
        "version",
        "workspaceID",
        "workspaceTabID",
        "generatedTitle",
        "lastProgramTitle",
        "selectedPaneContentID",
        "lastFocusedTerminalLikePaneContentID",
        "focusHistory",
        "sidebarState",
        "createdAt",
        "updatedAt",
      ]
    )

    let sidebarObject = try XCTUnwrap(payloadObject["sidebarState"] as? [String: Any])
    XCTAssertEqual(Set(sidebarObject.keys), ["activeMode", "isVisible", "modeWidths"])
    XCTAssertEqual(sidebarObject["activeMode"] as? String, "files")
    XCTAssertEqual(sidebarObject["isVisible"] as? Bool, true)
    XCTAssertEqual((sidebarObject["modeWidths"] as? [String: Double])?["files"], 260)

    for fragment in [
      "entries",
      "stat",
      "contents",
      "expanded",
      "selectedPath",
      "filters",
      "requestID",
      "generation",
      "listing",
      "watch",
      "failure",
      "rootPath",
      "directoryPath",
      "fileTree",
    ] {
      XCTAssertFalse(payload.contains(fragment), fragment)
    }
  }

  func testProjectionPersistsBestEffortWindowMetadata() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      windowMetadata: SessionWindowMetadata(
        frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
        isMiniaturized: false,
        isFullscreen: true
      ),
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertTrue(snapshot.windows[0].payload.contains(#""windowFrame""#))
    XCTAssertTrue(snapshot.windows[0].payload.contains(#""isFullscreen":true"#))
    XCTAssertFalse(snapshot.windows[0].payload.contains(#""workspaceID":"default""#))
    XCTAssertFalse(snapshot.windows[0].payload.contains(#""selectedWorkspaceTabID""#))
    let windowPayload = try projectionDecoder().decode(
      SessionWindowPayloadV2.self,
      from: Data(snapshot.windows[0].payload.utf8)
    )
    XCTAssertEqual(windowPayload.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID.rawValue)
  }

  func testProjectionWritesWorkspaceAwarePayloadRows() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let workspacePayload = try projectionDecoder().decode(
      SessionWorkspacePayloadV1.self,
      from: Data(try XCTUnwrap(snapshot.workspaces.first?.payload).utf8)
    )
    let tabPayload = try projectionDecoder().decode(
      SessionWorkspaceTabPayloadV2.self,
      from: Data(try XCTUnwrap(snapshot.workspaceTabs.first?.payload).utf8)
    )

    XCTAssertEqual(workspacePayload.workspaceID, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(workspacePayload.selectedWorkspaceTabID, "tab-1")
    XCTAssertEqual(tabPayload.workspaceID, WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(tabPayload.workspaceTabID, "tab-1")
  }

  func testProjectionPersistsPanePositionsFromLayoutTreeOrder() throws {
    let store = WorkspaceTabStore.restoredFixtureWithPaneContentsOrderDifferentFromLayoutOrder()

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    XCTAssertEqual(snapshot.paneTabs.map(\.id), ["pane-layout-first", "pane-layout-second"])
    XCTAssertEqual(snapshot.paneTabs.map(\.position), [0, 1])
  }

  func testProjectionOmitsDeniedEnvironmentKeysFromSQLitePayload() throws {
    let denied = [
      "PATH": "/custom",
      "HOME": "/Users/example",
      "SHELL": "/bin/zsh",
      "TOKEN": "token",
      "SECRET": "secret",
      "PASSWORD": "password",
      "KEY": "key",
      "CREDENTIAL": "credential",
      "API_TOKEN": "api-token",
      "DB_SECRET": "db-secret",
      "SSH_PASSWORD": "ssh-password",
      "PRIVATE_KEY": "private-key",
      "CREDENTIAL_FILE": "credential-file",
      "IBUDO_WORKSPACE_ID": "workspace-main",
      "IBUDO_WORKSPACE_TAB_ID": "tab-a",
      "IBUDO_PANE_ID": "pane-a",
      "IBUDO_PANE_INDEX": "1",
      "IBUDO_SOCKET_PATH": "/tmp/socket",
      "CUSTOM_VALUE": "custom",
    ]
    let store = WorkspaceTabStore.restoredFixture(environmentOverrides: denied)

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    for key in denied.keys {
      XCTAssertFalse(snapshot.paneTabs[0].payload.contains(key), key)
    }
  }

  func testProjectedTerminalEnvironmentOverridesDoNotRestoreAsLiveOverrides() throws {
    let store = WorkspaceTabStore.restoredFixture(
      environmentOverrides: [
        "PATH": "/custom",
        "IBUDO_PANE_ID": "pane-a",
        "CUSTOM_VALUE": "custom",
      ],
      shellIntegrationStatus: .injected
    )
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: snapshot,
      restoreOnStartup: .lastSession
    )

    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(workspace.tabs[0].paneContents[0].terminalContext?.environmentOverrides, [:])
    XCTAssertEqual(
      workspace.tabs[0].paneContents[0].terminalContext?.shellIntegrationStatus, .requested)
  }

  func testProjectionPersistsSSHTerminalContextSeparatelyFromLocalTerminalContext() throws {
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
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
            connectionState: .failed,
            programTitle: "ssh prod"
          ),
          fallbackTitle: "ssh prod"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-ssh"),
        selectedSlotID: "slot-ssh",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-ssh", contentIDs: ["pane-ssh"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-ssh",
        lastFocusedTerminalLikePaneContentID: "pane-ssh",
        focusHistory: ["pane-ssh"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(try XCTUnwrap(snapshot.paneTabs.first?.payload).utf8)
    )
    XCTAssertEqual(snapshot.paneTabs.first?.kind, PaneKind.sshTerminal.rawValue)
    XCTAssertEqual(payload.kind, PaneKind.sshTerminal.rawValue)
    XCTAssertNil(payload.terminalContext)
    XCTAssertEqual(payload.sshTerminalContext?.hostIntent.rawHost, "prod")
    XCTAssertEqual(payload.sshTerminalContext?.requestedRemoteCWD?.path, "/srv/app")
    XCTAssertNil(payload.sshTerminalContext?.reportedRemoteCWD)
    XCTAssertNil(payload.sshTerminalContext?.remoteCapabilitySessionID)
    XCTAssertEqual(payload.sshTerminalContext?.remoteCapabilityState, .notStarted)
    XCTAssertEqual(payload.sshTerminalContext?.connectionState, .idle)
  }

  func testProjectionPersistsFilePreviewContextWithoutLoadedFileText() throws {
    let loadedFileText = "fixture text that must never be stored in session payload"
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/repo/docs/../README.md", rootPath: "/repo"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 12, column: 4, verticalOffset: 32),
      selection: FilePreviewSelection(start: 3, end: 9),
      metadata: FilePreviewPersistedMetadata(
        displayName: "README.md",
        detectedType: .text,
        byteCount: loadedFileText.utf8.count,
        contentTypeIdentifier: "public.plain-text"
      )
    )
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
          id: "pane-preview",
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: context,
          fallbackTitle: "README.md"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-preview"),
        selectedSlotID: "slot-preview",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-preview", contentIDs: ["pane-preview"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-preview",
        lastFocusedTerminalLikePaneContentID: nil,
        focusHistory: ["pane-preview"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payloadJSON = try XCTUnwrap(snapshot.paneTabs.first?.payload)
    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(payloadJSON.utf8)
    )

    XCTAssertEqual(snapshot.paneTabs.first?.kind, PaneKind.filePreview.rawValue)
    XCTAssertEqual(payload.kind, PaneKind.filePreview.rawValue)
    XCTAssertEqual(payload.filePreviewContext, context)
    XCTAssertNil(payload.terminalContext)
    XCTAssertNil(payload.sshTerminalContext)
    XCTAssertFalse(payloadJSON.contains(loadedFileText))
  }

  func testProjectionPersistsBrowserIntentWithoutRuntimeState() throws {
    let context = BrowserPaneContext(
      currentURL: try XCTUnwrap(URL(string: "https://example.com/docs")),
      profileID: try BrowserProfileID("work"),
      title: String(repeating: "B", count: 1_000),
      lastCommittedURL: try XCTUnwrap(URL(string: "https://example.com/home")),
      isLoading: true,
      estimatedProgress: 0.75,
      canGoBack: true,
      canGoForward: true,
      lastError: BrowserPaneError(code: "network", message: "transient failure")
    )
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
          id: "pane-browser",
          displayIndex: 1,
          kind: .browser,
          browserContext: context,
          fallbackTitle: "Browser 1"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-browser"),
        selectedSlotID: "slot-browser",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-browser", contentIDs: ["pane-browser"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-browser",
        lastFocusedTerminalLikePaneContentID: nil,
        focusHistory: ["pane-browser"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payloadJSON = try XCTUnwrap(snapshot.paneTabs.first?.payload)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)) as? [String: Any]
    )
    let browserContext = try XCTUnwrap(object["browserContext"] as? [String: Any])

    XCTAssertEqual(snapshot.paneTabs.first?.kind, PaneKind.browser.rawValue)
    XCTAssertEqual(object["kind"] as? String, PaneKind.browser.rawValue)
    XCTAssertEqual(browserContext["currentURL"] as? String, "https://example.com/docs")
    XCTAssertEqual(browserContext["profileID"] as? String, "work")
    XCTAssertEqual(browserContext["lastCommittedURL"] as? String, "https://example.com/home")
    XCTAssertLessThanOrEqual(try XCTUnwrap(browserContext["title"] as? String).count, 256)
    XCTAssertNil(browserContext["isLoading"])
    XCTAssertNil(browserContext["estimatedProgress"])
    XCTAssertNil(browserContext["canGoBack"])
    XCTAssertNil(browserContext["canGoForward"])
    XCTAssertNil(browserContext["lastError"])
    XCTAssertFalse(payloadJSON.contains("WKWebView"))
    XCTAssertFalse(payloadJSON.contains("transient failure"))
  }

  func testProjectionPersistsTypedChangesPaneContext() throws {
    let context = ChangesPaneContext(
      repoRoot: "/repo/../repo",
      sourceWorkspaceID: WorkspaceStore.defaultWorkspaceID,
      sourceWorkspaceTabID: "tab-a",
      sourcePaneContentID: "pane-terminal",
      selectedFile: "Sources/App.swift"
    )
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
          id: "pane-changes",
          displayIndex: 1,
          kind: .changes,
          changesContext: context,
          fallbackTitle: "Changes 1"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-changes"),
        selectedSlotID: "slot-changes",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-changes", contentIDs: ["pane-changes"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-changes",
        lastFocusedTerminalLikePaneContentID: nil,
        focusHistory: ["pane-changes"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payloadJSON = try XCTUnwrap(snapshot.paneTabs.first?.payload)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)) as? [String: Any]
    )
    let changesContext = try XCTUnwrap(object["changesContext"] as? [String: Any])
    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(payloadJSON.utf8)
    )

    XCTAssertEqual(snapshot.paneTabs.first?.kind, PaneKind.changes.rawValue)
    XCTAssertEqual(object["kind"] as? String, PaneKind.changes.rawValue)
    XCTAssertEqual(changesContext["repoRoot"] as? String, "/repo")
    XCTAssertEqual((changesContext["repositoryID"] as? [String: Any])?["root"] as? String, "/repo")
    XCTAssertEqual(changesContext["sourceWorkspaceID"] as? String, "base")
    XCTAssertEqual(changesContext["sourceWorkspaceTabID"] as? String, "tab-a")
    XCTAssertEqual(changesContext["sourcePaneContentID"] as? String, "pane-terminal")
    XCTAssertEqual(changesContext["openedFromPanelMode"] as? String, "git")
    XCTAssertEqual(changesContext["selectedFile"] as? String, "Sources/App.swift")
    XCTAssertEqual(changesContext["diffMode"] as? String, "working_tree_combined")
    XCTAssertEqual(changesContext["displayMode"] as? String, "unified")
    XCTAssertEqual(payload.changesContext, context)
    XCTAssertNil(payload.terminalContext)
    XCTAssertNil(payload.sshTerminalContext)
  }

  func testProjectionDoesNotPersistOverlongBrowserLastCommittedURLUnbounded() throws {
    let maximumPersistedURLLength = 2_048
    let overlongLastCommittedURL = try XCTUnwrap(
      URL(
        string:
          "https://example.com/\(String(repeating: "a", count: maximumPersistedURLLength + 128))")
    )
    let currentURL = try XCTUnwrap(URL(string: "https://example.com/docs"))
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
          id: "pane-browser",
          displayIndex: 1,
          kind: .browser,
          browserContext: BrowserPaneContext(
            currentURL: currentURL,
            profileID: try BrowserProfileID("work"),
            lastCommittedURL: overlongLastCommittedURL
          ),
          fallbackTitle: "Browser 1"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-browser"),
        selectedSlotID: "slot-browser",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-browser", contentIDs: ["pane-browser"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-browser",
        lastFocusedTerminalLikePaneContentID: nil,
        focusHistory: ["pane-browser"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payloadJSON = try XCTUnwrap(snapshot.paneTabs.first?.payload)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)) as? [String: Any]
    )
    let browserContext = try XCTUnwrap(object["browserContext"] as? [String: Any])

    XCTAssertEqual(browserContext["currentURL"] as? String, currentURL.absoluteString)
    if let persistedLastCommittedURL = browserContext["lastCommittedURL"] as? String {
      XCTAssertLessThanOrEqual(persistedLastCommittedURL.count, maximumPersistedURLLength)
    }
  }

  func testProjectionBoundsPersistedFilePreviewMetadata() throws {
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo"),
      metadata: FilePreviewPersistedMetadata(
        displayName: String(repeating: "d", count: 1_000),
        detectedType: .text,
        byteCount: 12,
        contentTypeIdentifier: String(repeating: "u", count: 1_000)
      )
    )
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
          id: "pane-preview",
          displayIndex: 1,
          kind: .filePreview,
          filePreviewContext: context,
          fallbackTitle: "README.md"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-preview"),
        selectedSlotID: "slot-preview",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-preview", contentIDs: ["pane-preview"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-preview",
        lastFocusedTerminalLikePaneContentID: nil,
        focusHistory: ["pane-preview"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(try XCTUnwrap(snapshot.paneTabs.first?.payload).utf8)
    )

    let metadata = try XCTUnwrap(payload.filePreviewContext?.metadata)
    XCTAssertLessThanOrEqual(metadata.displayName.count, 256)
    XCTAssertLessThanOrEqual(try XCTUnwrap(metadata.contentTypeIdentifier).count, 128)
    XCTAssertEqual(metadata.detectedType, .text)
    XCTAssertEqual(metadata.byteCount, 12)
  }

  func testProjectionKeepsLocalTerminalWithSSHMetadataAsTerminal() throws {
    let store = WorkspaceTabStore.restoredFixture(
      paneContents: [
        PaneContentRecord(
          id: "pane-local",
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(
            requestedCWD: "/repo",
            titleMetadata: TerminalTitleMetadata(programTitle: "ssh prod")
          ),
          fallbackTitle: "ssh prod"
        )
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-local"),
        selectedSlotID: "slot-local",
        slotRecords: [WorkspaceTabStore.slot(id: "slot-local", contentIDs: ["pane-local"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-local",
        lastFocusedTerminalLikePaneContentID: "pane-local",
        focusHistory: ["pane-local"]
      )
    )

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )
    let payload = try projectionDecoder().decode(
      SessionPanePayloadV1.self,
      from: Data(try XCTUnwrap(snapshot.paneTabs.first?.payload).utf8)
    )

    XCTAssertEqual(snapshot.paneTabs.first?.kind, PaneKind.terminal.rawValue)
    XCTAssertEqual(payload.kind, PaneKind.terminal.rawValue)
    XCTAssertNotNil(payload.terminalContext)
    XCTAssertNil(payload.sshTerminalContext)
  }

  func testProjectedLayoutPayloadDecodesIntoRuntimeLayoutState() throws {
    let store = WorkspaceTabStore.restoredFixtureWithPaneContentsOrderDifferentFromLayoutOrder()
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let payload = try projectionDecoder().decode(
      SessionLayoutPayloadV1.self,
      from: Data(try XCTUnwrap(snapshot.layoutSnapshots.first?.payload).utf8)
    )

    XCTAssertEqual(
      payload.layoutState.validationResult(contentIDs: ["pane-layout-first", "pane-layout-second"]),
      .valid)
    XCTAssertEqual(
      payload.layoutState.root.leafSlotIDs.map(\.rawValue),
      ["slot-layout-first", "slot-layout-second"])
  }

  func testProjectionPrunesStaleLayoutSlotsBeforePlannerRestore() throws {
    let store = WorkspaceTabStore.restoredFixtureWithPaneContentsOrderDifferentFromLayoutOrder()
    let snapshot = try SessionSnapshotProjection().snapshot(
      from: store,
      selectedWindowID: "main-window",
      now: Date(timeIntervalSince1970: 1)
    )

    let layoutPayload = try XCTUnwrap(snapshot.layoutSnapshots.first?.payload)
    XCTAssertFalse(layoutPayload.contains("slot-unreferenced"))
    XCTAssertFalse(layoutPayload.contains("pane-unreferenced"))

    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: snapshot,
      restoreOnStartup: .lastSession
    )

    XCTAssertFalse(plan.warnings.contains { $0.code == "layout_missing_panes" })
    XCTAssertEqual(
      try restoredWorkspace(plan).tabs[0].layoutState.root.leafSlotIDs.map(\.rawValue),
      [
        "slot-layout-first", "slot-layout-second",
      ])
    XCTAssertEqual(
      try restoredWorkspace(plan).tabs[0].paneContents.map(\.id.rawValue),
      ["pane-layout-first", "pane-layout-second"])
  }
}

private func projectionDecoder() -> JSONDecoder {
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  return decoder
}

private func restoredWorkspace(_ plan: SessionRestorePlan) throws -> RestoredSessionWorkspace {
  try XCTUnwrap(plan.workspaces.first)
}

extension WorkspaceTabStore {
  static func restoredFixtureWithPaneContentsOrderDifferentFromLayoutOrder() -> WorkspaceTabStore {
    restoredFixture(
      paneContents: [
        pane(id: "pane-unreferenced", displayIndex: 3),
        pane(id: "pane-layout-second", displayIndex: 2),
        pane(id: "pane-layout-first", displayIndex: 1),
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .split(
          SerializedSplitLayoutBranch(
            id: "branch-layout",
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(slotID: "slot-layout-first"),
            second: .leaf(slotID: "slot-layout-second")
          )
        ),
        selectedSlotID: "slot-layout-second",
        slotRecords: [
          slot(id: "slot-layout-second", contentIDs: ["pane-layout-second"]),
          slot(id: "slot-unreferenced", contentIDs: ["pane-unreferenced"]),
          slot(id: "slot-layout-first", contentIDs: ["pane-layout-first"]),
        ]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-layout-first",
        lastFocusedTerminalLikePaneContentID: "pane-layout-first",
        focusHistory: ["pane-layout-first", "pane-layout-second"]
      )
    )
  }

  static func restoredFixtureWithComposerDraftAndMaximizedPane() -> WorkspaceTabStore {
    restoredFixture(
      composerState: ComposerTabState(draft: "draft should not persist", isExpanded: true),
      maximizedPaneContentID: "pane-a"
    )
  }

  static func restoredFixture(
    environmentOverrides: [String: String] = [:],
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested
  ) -> WorkspaceTabStore {
    restoredFixture(
      paneContents: [
        pane(
          id: "pane-a",
          terminalContext: terminalContext(
            environmentOverrides: environmentOverrides,
            shellIntegrationStatus: shellIntegrationStatus
          ))
      ],
      layoutState: WorkspaceTabLayoutState(
        root: .leaf(slotID: "slot-a"),
        selectedSlotID: "slot-a",
        slotRecords: [slot(id: "slot-a", contentIDs: ["pane-a"])]
      ),
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-a",
        lastFocusedTerminalLikePaneContentID: "pane-a",
        focusHistory: ["pane-a"]
      )
    )
  }

  fileprivate static func restoredFixture(
    paneContents: [PaneContentRecord] = [pane(id: "pane-a")],
    layoutState: WorkspaceTabLayoutState = WorkspaceTabLayoutState(
      root: .leaf(slotID: "slot-a"),
      selectedSlotID: "slot-a",
      slotRecords: [slot(id: "slot-a", contentIDs: ["pane-a"])]
    ),
    composerState: ComposerTabState = ComposerTabState(),
    focusState: WorkspaceTabFocusState = WorkspaceTabFocusState(
      selectedPaneContentID: "pane-a",
      lastFocusedTerminalLikePaneContentID: "pane-a",
      focusHistory: ["pane-a"]
    ),
    sidebarState: RightSidebarTabState = RightSidebarTabState(
      activeMode: .git, isVisible: false, modeWidths: [.git: 320]),
    maximizedPaneContentID: PaneContentID? = nil
  ) -> WorkspaceTabStore {
    let now = Date(timeIntervalSince1970: 1)
    let tab = WorkspaceTabRecord(
      id: "tab-a",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: layoutState,
      paneContents: paneContents,
      composerState: composerState,
      sidebarState: sidebarState,
      focusState: focusState,
      maximizedPaneContentID: maximizedPaneContentID,
      createdAt: now,
      updatedAt: now
    )
    return WorkspaceTabStore(
      restoredTabs: [tab], selectedTabID: tab.id, defaultTerminalCWD: "/repo")
  }

  private static func pane(
    id: PaneContentID,
    displayIndex: Int = 1,
    terminalContext: TerminalPaneContext = terminalContext()
  ) -> PaneContentRecord {
    PaneContentRecord(
      id: id,
      displayIndex: displayIndex,
      kind: .terminal,
      terminalContext: terminalContext,
      fallbackTitle: "Terminal \(displayIndex)"
    )
  }

  fileprivate static func slot(id: PaneSlotID, contentIDs: [PaneContentID]) -> PaneSlotRecord {
    PaneSlotRecord(
      id: id,
      contentIDs: contentIDs,
      selectedContentID: contentIDs.first,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
  }

  private static func terminalContext(
    environmentOverrides: [String: String] = [:],
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested
  ) -> TerminalPaneContext {
    TerminalPaneContext(
      requestedCWD: "/repo",
      reportedCWD: "/repo/project",
      titleMetadata: TerminalTitleMetadata(programTitle: "zsh", lastReportedTitle: "zsh"),
      shellIntegrationStatus: shellIntegrationStatus,
      environmentOverrides: environmentOverrides
    )
  }
}
