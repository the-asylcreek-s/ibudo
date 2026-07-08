import Foundation
import IbudoCore
import Testing

@Suite("FileTreePolicySwiftPMTests")
struct FileTreePolicySwiftPMTests {
  @Test
  func pathValidationNormalizesOnlyLocalAbsolutePaths() throws {
    #expect(try FileTreePolicy.validateLocalAbsolutePath("/tmp/project/../project") == "/tmp/project")
    #expect(try FileTreePolicy.validateLocalAbsolutePath("/tmp/http://notes.txt") == "/tmp/http:/notes.txt")
    #expect(
      try FileTreePolicy.validateLocalAbsolutePath("/tmp/project/note:todo.txt")
        == "/tmp/project/note:todo.txt"
    )

    #expect(throws: FileTreePathValidationError.emptyPath) {
      try FileTreePolicy.validateLocalAbsolutePath(" ")
    }
    #expect(throws: FileTreePathValidationError.relativePath) {
      try FileTreePolicy.validateLocalAbsolutePath("Sources/App.swift")
    }
    #expect(throws: FileTreePathValidationError.remotePath) {
      try FileTreePolicy.validateLocalAbsolutePath("ssh://prod/srv/app.log")
    }
    #expect(throws: FileTreePathValidationError.remotePath) {
      try FileTreePolicy.validateLocalAbsolutePath("user@prod:/srv/app.log")
    }
    #expect(throws: FileTreePathValidationError.nulByte) {
      try FileTreePolicy.validateLocalAbsolutePath("/tmp/a\u{0}b")
    }
    #expect(throws: FileTreePathValidationError.nonNormalizablePath) {
      try FileTreePolicy.validateLocalAbsolutePath("/../secret")
    }
  }

  @Test
  func containmentAndRelativePathAreLexical() throws {
    #expect(try FileTreePolicy.isLexicallyContained(path: "/tmp/project", root: "/tmp/project"))
    #expect(try FileTreePolicy.isLexicallyContained(path: "/tmp/project/Sources", root: "/tmp/project"))
    #expect(try FileTreePolicy.isLexicallyContained(path: "/tmp/file.txt", root: "/"))
    #expect(!(try FileTreePolicy.isLexicallyContained(path: "/tmp/project2", root: "/tmp/project")))
    #expect(try FileTreePolicy.relativePath(rootPath: "/tmp/project", absolutePath: "/tmp/project") == "")
    #expect(
      try FileTreePolicy.relativePath(
        rootPath: "/tmp/project",
        absolutePath: "/tmp/project/Sources/App.swift"
      ) == "Sources/App.swift"
    )
    #expect(throws: FileTreePathValidationError.outsideRoot) {
      try FileTreePolicy.relativePath(rootPath: "/tmp/project", absolutePath: "/tmp/other/App.swift")
    }
  }

  @Test
  func entryIDsDeriveFromNormalizedPathIdentityWithinRoot() throws {
    let first = try FileTreePolicy.entryID(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Sources/../Sources/App.swift"
    )
    let second = try FileTreePolicy.entryID(
      rootPath: "/tmp/project/.",
      absolutePath: "/tmp/project/Sources/App.swift"
    )

    #expect(first == second)
    #expect(first.rawValue == "Sources/App.swift")
  }

  @Test
  func defaultFiltersHideDotfilesAndStaticNoise() throws {
    let entries = try [
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/README.md", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/.env", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/.git", kind: .directory),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/node_modules", kind: .directory),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/Sources", kind: .directory),
    ]

    let visible = FileTreePolicy.visibleEntries(entries, filters: FileTreeFilters())
      .map(\.name)
    let withHidden = FileTreePolicy.visibleEntries(
      entries,
      filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: false)
    ).map(\.name)
    let withNoise = FileTreePolicy.visibleEntries(
      entries,
      filters: FileTreeFilters(showHiddenDotfiles: false, showStaticNoise: true)
    ).map(\.name)

    #expect(visible == ["README.md", "Sources"])
    #expect(withHidden == ["README.md", ".env", "Sources"])
    #expect(withNoise == ["README.md", "node_modules", "Sources"])
  }

  @Test
  func sortedEntriesPlaceDirectoriesFirstThenUseStandardNameOrder() throws {
    let entries = try [
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/file-10.txt", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/Folder 2", kind: .directory),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/file-2.txt", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/Folder 10", kind: .directory),
    ]

    #expect(FileTreePolicy.sortedEntries(entries).map(\.name) == [
      "Folder 2", "Folder 10", "file-2.txt", "file-10.txt",
    ])
  }

  @Test
  func packageEntriesDefaultToContainerChildStateAndSortWithDirectories() throws {
    let entries = try [
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/a.txt", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/App.app", kind: .package),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/Sources", kind: .directory),
    ]

    #expect(entries[1].childState == .unloaded)
    #expect(FileTreePolicy.sortedEntries(entries).map(\.name) == [
      "App.app", "Sources", "a.txt",
    ])
  }

  @Test
  func cappedListingLimitsReturnedRowsAndExposesMetadata() throws {
    let entries = try (0..<2_005).map { index in
      try FileTreeEntry(
        rootPath: "/tmp/project",
        absolutePath: "/tmp/project/file-\(index).txt",
        kind: .file
      )
    }

    let listing = FileTreePolicy.cappedListing(entries)

    #expect(FileTreePolicy.defaultRowLimit == 2_000)
    #expect(listing.entries.count == 2_000)
    #expect(listing.isLimited)
    #expect(listing.totalEntryCount == 2_005)
    #expect(listing.rowLimit == 2_000)
  }

  @Test
  func preparedListingFiltersSortsAndCapsEntries() throws {
    let entries = try [
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/z.txt", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/.env", kind: .file),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/Sources", kind: .directory),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/build", kind: .directory),
      FileTreeEntry(rootPath: "/tmp/project", absolutePath: "/tmp/project/a.txt", kind: .file),
    ]

    let listing = FileTreePolicy.prepareListing(
      entries: entries,
      filters: FileTreeFilters(),
      limit: 2
    )

    #expect(listing.entries.map(\.name) == ["Sources", "a.txt"])
    #expect(listing.isLimited)
    #expect(listing.totalEntryCount == 3)
    #expect(listing.rowLimit == 2)
  }

  @Test
  func staleResultChecksRequireMatchingRequestIdentity() throws {
    let current = try FileTreeRequestIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/tmp/project",
      directoryPath: "/tmp/project",
      sourcePaneContentID: "pane-1",
      contextGeneration: .initial,
      requestID: "request-1"
    )

    #expect(!FileTreePolicy.isStale(resultFor: current, current: current))
    #expect(FileTreePolicy.isStale(resultFor: current.withRequestID("old"), current: current))
  }
}
