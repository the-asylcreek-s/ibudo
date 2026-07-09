import Foundation
import IbudoCore
import Testing

@Suite("FileWatchRoutingPolicySwiftPMTests")
struct FileWatchRoutingPolicySwiftPMTests {
  @Test
  func treeEventRoutesChangedFileToNearestLoadedParent() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"]
    )
    let event = try treeEvent(kind: .changed, changedPaths: ["/tmp/project/Sources/App/Main.swift"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources/App")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeEventRoutesChangedLoadedExpandedDirectoryToItself() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"]
    )
    let event = try treeEvent(kind: .changed, changedPaths: ["/tmp/project/Sources/App"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources/App")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeEventRoutesRemovedLoadedDirectoryToNearestLoadedParent() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"]
    )
    let event = try treeEvent(kind: .removed, changedPaths: ["/tmp/project/Sources/App"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeEventRoutesUnknownLoadedDirectoryToNearestLoadedParent() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"]
    )
    let event = try treeEvent(kind: .unknown, changedPaths: ["/tmp/project/Sources/App"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeEventRoutesChangedLoadedCollapsedDirectoryToItself() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
      expandedDirectories: ["/tmp/project/Sources"]
    )
    let event = try treeEvent(kind: .changed, changedPaths: ["/tmp/project/Sources/App"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources/App")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeEventRoutesChangedExpandedDirectoryToItselfBeforeItIsLoaded() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources"],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"]
    )
    let event = try treeEvent(kind: .changed, changedPaths: ["/tmp/project/Sources/App"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources/App")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeEventRoutesChangedDirectoryToNearestLoadedParentWhenNotExpandedLoaded() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources"],
      expandedDirectories: ["/tmp/project/Sources"]
    )
    let event = try treeEvent(kind: .created, changedPaths: ["/tmp/project/Sources/New"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey("/tmp/project/Sources")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [expectedKey]))
  }

  @Test
  func treeRescanRoutesRootPlusExpandedLoadedDirectoriesOnly() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: [
        "/tmp/project",
        "/tmp/project/Sources",
        "/tmp/project/Sources/App",
        "/tmp/project/Tests",
      ],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Tests", "/tmp/project/Docs"]
    )
    let event = try treeEvent(kind: .rescan, changedPaths: ["/tmp/project"])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let rootKey = try treeKey("/tmp/project")
    let sourcesKey = try treeKey("/tmp/project/Sources")
    let testsKey = try treeKey("/tmp/project/Tests")

    #expect(decision == FileWatchTreeRoutingDecision(refreshKeys: [
      rootKey,
      sourcesKey,
      testsKey,
    ]))
  }

  @Test
  func treeRootChangedOrUnknownRoutesLikeBroadRescan() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Tests"],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Tests"]
    )
    let changedRoot = try treeEvent(kind: .changed, changedPaths: ["/tmp/project"])
    let unknownRoot = try treeEvent(kind: .unknown, changedPaths: ["/tmp/project"])
    let expected = FileWatchTreeRoutingDecision(refreshKeys: [
      try treeKey("/tmp/project"),
      try treeKey("/tmp/project/Sources"),
      try treeKey("/tmp/project/Tests"),
    ])

    #expect(FileWatchRoutingPolicy.routeTreeEvent(changedRoot, panelState: state) == expected)
    #expect(FileWatchRoutingPolicy.routeTreeEvent(unknownRoot, panelState: state) == expected)
  }

  @Test
  func treeRoutingRejectsMismatchedScopeOrPanelRoot() throws {
    let state = try panelState(root: "/tmp/project", loadedDirectories: ["/tmp/project"])
    let otherRootEvent = try LocalFileWatchEvent(
      scope: .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/tmp/other",
        sourcePaneContentID: "pane-1"
      ),
      kind: .changed,
      changedPaths: ["/tmp/other/README.md"],
      generation: .initial
    )
    let previewEvent = try LocalFileWatchEvent(
      scope: .previewPane(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        context: FilePreviewPaneContext(location: LocalFileLocation(path: "/tmp/project/README.md")),
        recoveryRootPath: "/tmp/project"
      ),
      kind: .changed,
      changedPaths: ["/tmp/project/README.md"],
      generation: .initial
    )

    #expect(FileWatchRoutingPolicy.routeTreeEvent(otherRootEvent, panelState: state).refreshKeys.isEmpty)
    #expect(FileWatchRoutingPolicy.routeTreeEvent(previewEvent, panelState: state).refreshKeys.isEmpty)
  }

  @Test
  func treeRefreshKeyValidatesConstructedAndDecodedPathInvariants() throws {
    let key = try FileWatchTreeRefreshKey(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project/../project",
      directoryPath: "/tmp/project/Sources/..",
      sourcePaneContentID: "pane-1"
    )

    #expect(key.rootPath == "/tmp/project")
    #expect(key.directoryPath == "/tmp/project")

    #expect(throws: (any Error).self) {
      _ = try FileWatchTreeRefreshKey(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        panelMode: .files,
        rootPath: "/tmp/project",
        directoryPath: "/tmp/other",
        sourcePaneContentID: "pane-1"
      )
    }

    let outsideRootJSON = """
      {
        "workspaceID": { "rawValue": "workspace-1" },
        "workspaceTabID": { "rawValue": "tab-1" },
        "panelMode": "files",
        "rootPath": "/tmp/project",
        "directoryPath": "/tmp/other",
        "sourcePaneContentID": { "rawValue": "pane-1" }
      }
      """.data(using: .utf8)!
    let relativeRootJSON = """
      {
        "workspaceID": { "rawValue": "workspace-1" },
        "workspaceTabID": { "rawValue": "tab-1" },
        "panelMode": "files",
        "rootPath": "project",
        "directoryPath": "/tmp/project",
        "sourcePaneContentID": { "rawValue": "pane-1" }
      }
      """.data(using: .utf8)!

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(FileWatchTreeRefreshKey.self, from: outsideRootJSON)
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(FileWatchTreeRefreshKey.self, from: relativeRootJSON)
    }
  }

  @Test
  func previewRoutingUsesCapturedLocationNotFilesPanelRoot() throws {
    let event = try previewEvent(
      watchedFile: "/tmp/project/README.md",
      recoveryRoot: "/tmp/project",
      changedPaths: ["/tmp/project/README.md"]
    )

    let decision = FileWatchRoutingPolicy.routePreviewEvent(event)

    #expect(decision == FileWatchPreviewRoutingDecision(refreshKeys: [
      FileWatchPreviewRefreshKey(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        location: try LocalFileLocation(path: "/tmp/project/README.md", rootPath: "/tmp/project")
      )
    ]))
  }

  @Test
  func previewRoutingAcceptsParentAndRecoveryAncestorEvents() throws {
    let parentEvent = try previewEvent(
      watchedFile: "/tmp/project/Sources/App.swift",
      recoveryRoot: "/tmp/project",
      changedPaths: ["/tmp/project/Sources"]
    )
    let recoveryEvent = try previewEvent(
      watchedFile: "/tmp/project/Sources/App.swift",
      recoveryRoot: "/tmp/project",
      changedPaths: ["/tmp/project"]
    )

    let expectedKey = try previewKey()

    #expect(FileWatchRoutingPolicy.routePreviewEvent(parentEvent).refreshKeys == [expectedKey])
    #expect(FileWatchRoutingPolicy.routePreviewEvent(recoveryEvent).refreshKeys == [expectedKey])
  }

  @Test
  func previewRoutingDoesNotReceiveUnrelatedPreviewEvents() {
    #expect(throws: LocalFileWatchValidationError.outsideRoot) {
      try previewEvent(
        watchedFile: "/tmp/project/Sources/App.swift",
        recoveryRoot: "/tmp/project",
        changedPaths: ["/tmp/project/Sources/Other.swift"]
      )
    }
  }

  @Test
  func routingDecisionsAreHashable() throws {
    let treeDecision = FileWatchTreeRoutingDecision(refreshKeys: [try treeKey("/tmp/project")])
    let previewDecision = FileWatchPreviewRoutingDecision(refreshKeys: [try previewKey()])

    #expect(Set([treeDecision, treeDecision]).count == 1)
    #expect(Set([previewDecision, previewDecision]).count == 1)
  }

  private func treeEvent(kind: LocalFileWatchEventKind, changedPaths: [String]) throws -> LocalFileWatchEvent {
    try LocalFileWatchEvent(
      scope: .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/tmp/project",
        sourcePaneContentID: "pane-1"
      ),
      kind: kind,
      changedPaths: changedPaths,
      generation: .initial
    )
  }

  private func previewEvent(
    watchedFile: String,
    recoveryRoot: String,
    changedPaths: [String]
  ) throws -> LocalFileWatchEvent {
    try LocalFileWatchEvent(
      scope: .previewPane(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        context: FilePreviewPaneContext(
          location: LocalFileLocation(path: watchedFile, rootPath: recoveryRoot)
        ),
        recoveryRootPath: recoveryRoot
      ),
      kind: .changed,
      changedPaths: changedPaths,
      generation: .initial
    )
  }

  private func panelState(
    root: String,
    loadedDirectories: [String],
    expandedDirectories: [String] = []
  ) throws -> FileTreePanelState {
    let rootContext = try FileTreeRootContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: root,
      sourcePaneContentID: "pane-1"
    )
    var states: [String: FileTreeDirectoryState] = [:]

    for directory in loadedDirectories {
      let identity = try FileTreeRequestIdentity(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        panelMode: .files,
        rootPath: root,
        directoryPath: directory,
        sourcePaneContentID: "pane-1",
        contextGeneration: .initial,
        requestID: FileTreeRequestID("request-\(directory)")
      )
      states[directory] = .loaded(
        FileTreeDirectoryListing(entries: [], isLimited: false, totalEntryCount: 0),
        identity
      )
    }

    let expandedIDs = try Set(expandedDirectories.map {
      try FileTreePolicy.entryID(rootPath: root, absolutePath: $0)
    })

    return FileTreePanelState(
      rootContext: rootContext,
      directoryStates: states,
      expandedEntryIDs: expandedIDs
    )
  }

  private func treeKey(_ directoryPath: String) throws -> FileWatchTreeRefreshKey {
    try FileWatchTreeRefreshKey(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project",
      directoryPath: directoryPath,
      sourcePaneContentID: "pane-1"
    )
  }

  private func previewKey() throws -> FileWatchPreviewRefreshKey {
    FileWatchPreviewRefreshKey(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      location: try LocalFileLocation(path: "/tmp/project/Sources/App.swift", rootPath: "/tmp/project")
    )
  }
}
