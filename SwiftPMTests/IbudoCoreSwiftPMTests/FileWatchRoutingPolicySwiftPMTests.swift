import Foundation
import IbudoCore
import Testing

@Suite("FileWatchRoutingPolicySwiftPMTests")
struct FileWatchRoutingPolicySwiftPMTests {
  @Test(arguments: treeRoutingCases)
  func treeEventRoutesToExpectedDirectory(testCase: TreeRoutingCase) throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: testCase.loadedDirectories,
      expandedDirectories: testCase.expandedDirectories
    )
    let event = try treeEvent(kind: testCase.kind, changedPaths: [testCase.changedPath])

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)
    let expectedKey = try treeKey(testCase.expectedDirectory)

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

    #expect(
      decision
        == FileWatchTreeRoutingDecision(refreshKeys: [
          rootKey,
          sourcesKey,
          testsKey,
        ]))
  }

  @Test
  func changedDirectoriesMatchOnlyRootAndVisibleExpandedDirectories() throws {
    let state = try panelState(
      root: "/tmp/project",
      loadedDirectories: [
        "/tmp/project", "/tmp/project/Sources", "/tmp/project/Tests", "/tmp/project/Tests/Deep",
      ],
      expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Tests/Deep"]
    )
    let event = try treeEvent(
      kind: .directoryChanges,
      changedPaths: [
        "/tmp/project", "/tmp/project/Sources", "/tmp/project/Tests", "/tmp/project/Tests/Deep",
        "/tmp/project/Sources/Nested",
      ]
    )
    let changesBelowListedDirectories = try treeEvent(
      kind: .directoryChanges,
      changedPaths: ["/tmp/project/Sources/Nested", "/tmp/project/Tests/Deep"])
    let expectedKeys = [try treeKey("/tmp/project"), try treeKey("/tmp/project/Sources")]

    #expect(
      FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state).refreshKeys == expectedKeys)
    #expect(
      FileWatchRoutingPolicy.routeTreeEvent(changesBelowListedDirectories, panelState: state)
        .refreshKeys.isEmpty)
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
  func aRemoteRootRoutesLikeALocalOne() throws {
    var state = try panelState(root: "/srv/app", loadedDirectories: ["/srv/app"])
    state.rootContext = try FileTreeRootContext(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/srv/app",
      sourcePaneContentID: "pane-1", isRemote: true)
    let event = try treeEvent(kind: .directoryChanges, changedPaths: ["/srv/app"], root: "/srv/app")

    let decision = FileWatchRoutingPolicy.routeTreeEvent(event, panelState: state)

    #expect(decision.refreshKeys.map(\.directoryPath) == ["/srv/app"])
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
        context: FilePreviewPaneContext(
          location: LocalFileLocation(path: "/tmp/project/README.md")),
        recoveryRootPath: "/tmp/project"
      ),
      kind: .changed,
      changedPaths: ["/tmp/project/README.md"],
      generation: .initial
    )

    #expect(
      FileWatchRoutingPolicy.routeTreeEvent(otherRootEvent, panelState: state).refreshKeys.isEmpty)
    #expect(
      FileWatchRoutingPolicy.routeTreeEvent(previewEvent, panelState: state).refreshKeys.isEmpty)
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

    #expect(
      decision
        == FileWatchPreviewRoutingDecision(refreshKeys: [
          FileWatchPreviewRefreshKey(
            workspaceID: "workspace-1",
            workspaceTabID: "tab-1",
            paneID: "pane-1",
            location: .local(
              try LocalFileLocation(path: "/tmp/project/README.md", rootPath: "/tmp/project"))
          )
        ]))
  }

  @Test
  func remotePreviewWatchesItsFolderAndRoutesToItsOwnPane() throws {
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh-pane", launchIdentity: .testProfile(),
      rootPath: "/srv/app", path: "/srv/app/src/main.go")
    let previewLocation = FilePreviewLocation.remote(location)
    #expect(previewLocation.previewWatchRootPath == "/srv/app/src")

    let event = try LocalFileWatchEvent(
      scope: .previewPane(
        workspaceID: "workspace-1", workspaceTabID: "tab-1", paneID: "pane-1",
        context: FilePreviewPaneContext(location: previewLocation),
        recoveryRootPath: previewLocation.previewWatchRootPath),
      kind: .directoryChanges, changedPaths: ["/srv/app/src"], generation: .initial)

    #expect(
      FileWatchRoutingPolicy.routePreviewEvent(event).refreshKeys == [
        FileWatchPreviewRefreshKey(
          workspaceID: "workspace-1", workspaceTabID: "tab-1", paneID: "pane-1",
          location: previewLocation)
      ])
  }

  @Test
  func localPreviewWatchRootIsItsRootOrItsFolder() throws {
    let rooted = try LocalFileLocation(path: "/tmp/project/Sources/App.swift", rootPath: "/tmp/project")
    let unrooted = try LocalFileLocation(path: "/tmp/project/Sources/App.swift")
    #expect(FilePreviewLocation.local(rooted).previewWatchRootPath == "/tmp/project")
    #expect(FilePreviewLocation.local(unrooted).previewWatchRootPath == "/tmp/project/Sources")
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

  private func treeEvent(
    kind: LocalFileWatchEventKind, changedPaths: [String], root: String = "/tmp/project"
  ) throws -> LocalFileWatchEvent {
    try LocalFileWatchEvent(
      scope: .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: root,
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

    let expandedIDs = try Set(
      expandedDirectories.map {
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
      location: .local(
        try LocalFileLocation(path: "/tmp/project/Sources/App.swift", rootPath: "/tmp/project"))
    )
  }
}

struct TreeRoutingCase: Sendable, CustomStringConvertible {
  let name: String
  let kind: LocalFileWatchEventKind
  let changedPath: String
  let loadedDirectories: [String]
  let expandedDirectories: [String]
  let expectedDirectory: String

  var description: String { name }
}

private let treeRoutingCases = [
  TreeRoutingCase(
    name: "changed file routes to nearest loaded parent",
    kind: .changed,
    changedPath: "/tmp/project/Sources/App/Main.swift",
    loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
    expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"],
    expectedDirectory: "/tmp/project/Sources/App"
  ),
  TreeRoutingCase(
    name: "removed loaded directory routes to nearest loaded parent",
    kind: .removed,
    changedPath: "/tmp/project/Sources/App",
    loadedDirectories: ["/tmp/project", "/tmp/project/Sources", "/tmp/project/Sources/App"],
    expandedDirectories: ["/tmp/project/Sources", "/tmp/project/Sources/App"],
    expectedDirectory: "/tmp/project/Sources"
  ),
  TreeRoutingCase(
    name: "created directory routes to nearest loaded parent",
    kind: .created,
    changedPath: "/tmp/project/Sources/New",
    loadedDirectories: ["/tmp/project", "/tmp/project/Sources"],
    expandedDirectories: ["/tmp/project/Sources"],
    expectedDirectory: "/tmp/project/Sources"
  ),
]
