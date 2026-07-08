import Foundation
import IbudoCore
import Testing

@Suite("FileTreeContractSwiftPMTests")
struct FileTreeContractSwiftPMTests {
  @Test
  func rootContextNormalizesLocalRootAndCarriesTypedIdentity() throws {
    let context = try FileTreeRootContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project/../project",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 2,
      sourcePaneHasNvimContext: true,
      contextGeneration: .initial.next()
    )

    #expect(context.workspaceID == WorkspaceID("workspace-1"))
    #expect(context.workspaceTabID == WorkspaceTabID("tab-1"))
    #expect(context.rootPath == "/tmp/project")
    #expect(context.sourcePaneContentID == PaneContentID("pane-1"))
    #expect(context.sourcePaneTitle == "Terminal")
    #expect(context.sourcePaneIndex == 2)
    #expect(context.sourcePaneHasNvimContext)
    #expect(context.contextGeneration == FileTreeContextGeneration(1))
  }

  @Test
  func fileTreeEntryCarriesStableIdentityAndDirectoryChildState() throws {
    let entry = try FileTreeEntry(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Sources/App.swift",
      kind: .file,
      byteSize: 128,
      modificationDate: Date(timeIntervalSince1970: 10)
    )
    let movedRowEntry = try FileTreeEntry(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Sources/App.swift",
      kind: .file
    )
    let directory = try FileTreeEntry(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Sources",
      kind: .directory,
      childState: .unloaded
    )

    #expect(entry.id == movedRowEntry.id)
    #expect(entry.id.rawValue == "Sources/App.swift")
    #expect(entry.name == "App.swift")
    #expect(entry.absolutePath == "/tmp/project/Sources/App.swift")
    #expect(entry.relativePath == "Sources/App.swift")
    #expect(entry.kind == .file)
    #expect(entry.byteSize == 128)
    #expect(!entry.isHidden)
    #expect(!entry.isStaticNoise)
    #expect(entry.childState == .none)
    #expect(directory.childState == .unloaded)
  }

  @Test
  func panelStateDefaultsToFilesModeFiltersAndInitialGeneration() {
    let state = FileTreePanelState()

    #expect(state.rootContext == nil)
    #expect(state.directoryState == .idle)
    #expect(state.expandedEntryIDs.isEmpty)
    #expect(state.selectedEntryID == nil)
    #expect(state.filters == FileTreeFilters())
    #expect(state.requestGeneration == .initial)
  }

  @Test
  func requestIdentityAcceptsOnlyCurrentMatchingResult() throws {
    let identity = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project/../project",
      directoryPath: "/tmp/project/Sources/..",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )
    let sameIdentity = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project",
      directoryPath: "/tmp/project",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )

    #expect(identity.rootPath == "/tmp/project")
    #expect(identity.directoryPath == "/tmp/project")
    #expect(identity.accepts(resultFor: sameIdentity))
    #expect(!identity.accepts(resultFor: sameIdentity.withWorkspaceID("workspace-2")))
    #expect(!identity.accepts(resultFor: sameIdentity.withWorkspaceTabID("tab-2")))
    #expect(!identity.accepts(resultFor: sameIdentity.withPanelMode(.git)))
    #expect(!identity.accepts(resultFor: try sameIdentity.withRootPath("/tmp")))
    #expect(
      !identity.accepts(resultFor: try sameIdentity.withDirectoryPath("/tmp/project/Sources")))
    #expect(!identity.accepts(resultFor: sameIdentity.withSourcePaneContentID("pane-2")))
    #expect(!identity.accepts(resultFor: sameIdentity.withContextGeneration(.initial.next())))
    #expect(!identity.accepts(resultFor: sameIdentity.withRequestID("request-2")))
  }

  @Test
  func requestIdentityPathHelpersRejectInvalidPaths() throws {
    let identity = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project",
      directoryPath: "/tmp/project",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )

    #expect(throws: FileTreePathValidationError.outsideRoot) {
      try identity.withDirectoryPath("/tmp/other")
    }
    #expect(throws: FileTreePathValidationError.relativePath) {
      try identity.withRootPath("relative/root")
    }
    #expect(try identity.withRootPath("/tmp/project/..").rootPath == "/tmp")
  }

  @Test
  func directoryStateCarriesRequestAndExplicitUnavailableOrFailureReasons() throws {
    let identity = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project",
      directoryPath: "/tmp/project",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )
    let listing = FileTreeDirectoryListing(entries: [], isLimited: true, totalEntryCount: 2_050)

    #expect(FileTreeDirectoryState.loading(identity).requestIdentity == identity)
    #expect(FileTreeDirectoryState.loaded(listing, identity).requestIdentity == identity)
    #expect(
      FileTreeDirectoryState.failed(.outsideRoot, identity)
        == .failed(.outsideRoot, identity)
    )
    #expect(
      FileTreeDirectoryState.unavailable(.remoteUnavailable)
        == .unavailable(.remoteUnavailable)
    )
    #expect(listing.rowLimit == 2_000)
  }

  @Test
  func contractsRoundTripThroughCodable() throws {
    let entry = try FileTreeEntry(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/.git",
      kind: .directory,
      childState: .unavailable(.unreadable)
    )
    let panelState = try FileTreePanelState(
      rootContext: FileTreeRootContext(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/tmp/project",
        sourcePaneContentID: "pane-1"
      ),
      directoryState: .loaded(
        FileTreeDirectoryListing(entries: [entry], isLimited: false, totalEntryCount: 1),
        FileTreeRequestIdentity(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          panelMode: .files,
          rootPath: "/tmp/project",
          directoryPath: "/tmp/project",
          sourcePaneContentID: "pane-1",
          contextGeneration: .initial,
          requestID: "request-1"
        )
      ),
      expandedEntryIDs: [entry.id],
      selectedEntryID: entry.id,
      filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: false),
      requestGeneration: .initial.next()
    )

    let data = try JSONEncoder().encode(panelState)
    let decoded = try JSONDecoder().decode(FileTreePanelState.self, from: data)

    #expect(decoded == panelState)
  }

  @Test
  func fileTreeEntryDecodingNormalizesDerivedFieldsAndClampsByteSize() throws {
    let data = """
      {
        "id": { "rawValue": "wrong" },
        "name": "wrong",
        "absolutePath": "/tmp/project/../project/.env",
        "relativePath": ".env",
        "kind": "file",
        "byteSize": -12,
        "isHidden": false,
        "isStaticNoise": false,
        "childState": { "none": {} }
      }
      """.data(using: .utf8)!

    let entry = try JSONDecoder().decode(FileTreeEntry.self, from: data)

    #expect(entry.id == ".env")
    #expect(entry.name == ".env")
    #expect(entry.absolutePath == "/tmp/project/.env")
    #expect(entry.relativePath == ".env")
    #expect(entry.byteSize == 0)
    #expect(entry.isHidden)
    #expect(!entry.isStaticNoise)
  }

  @Test
  func fileTreeEntryDecodingRejectsMalformedPersistedPaths() {
    let data = """
      {
        "id": { "rawValue": "README.md" },
        "name": "README.md",
        "absolutePath": "ssh://prod/README.md",
        "relativePath": "README.md",
        "kind": "file",
        "isHidden": false,
        "isStaticNoise": false,
        "childState": { "none": {} }
      }
      """.data(using: .utf8)!

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(FileTreeEntry.self, from: data)
    }
  }

  @Test
  func fileTreeEntryDecodingRejectsMismatchedAbsoluteAndRelativePathIdentity() {
    let data = """
      {
        "id": { "rawValue": ".env" },
        "name": ".env",
        "absolutePath": "/tmp/project/README.md",
        "relativePath": ".env",
        "kind": "file",
        "isHidden": true,
        "isStaticNoise": false,
        "childState": { "none": {} }
      }
      """.data(using: .utf8)!

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(FileTreeEntry.self, from: data)
    }
  }

  @Test
  func directoryListingDecodingClampsAndCapsPersistedMetadata() throws {
    let data = """
      {
        "entries": [
          {
            "id": { "rawValue": "file-1.txt" },
            "name": "file-1.txt",
            "absolutePath": "/tmp/project/file-1.txt",
            "relativePath": "file-1.txt",
            "kind": "file",
            "isHidden": false,
            "isStaticNoise": false,
            "childState": { "none": {} }
          },
          {
            "id": { "rawValue": "file-2.txt" },
            "name": "file-2.txt",
            "absolutePath": "/tmp/project/file-2.txt",
            "relativePath": "file-2.txt",
            "kind": "file",
            "isHidden": false,
            "isStaticNoise": false,
            "childState": { "none": {} }
          }
        ],
        "isLimited": false,
        "totalEntryCount": -4,
        "rowLimit": 1
      }
      """.data(using: .utf8)!

    let listing = try JSONDecoder().decode(FileTreeDirectoryListing.self, from: data)

    #expect(listing.entries.map(\.relativePath) == ["file-1.txt"])
    #expect(listing.isLimited)
    #expect(listing.totalEntryCount == 2)
    #expect(listing.rowLimit == 1)
  }
}
