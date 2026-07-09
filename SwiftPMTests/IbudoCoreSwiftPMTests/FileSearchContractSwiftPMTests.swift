import Foundation
import IbudoCore
import Testing

@Suite("FileSearchContractSwiftPMTests")
struct FileSearchContractSwiftPMTests {
  @Test
  func rootIdentityNormalizesLocalRootAndCarriesTypedGenerations() throws {
    let identity = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project/../project",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial.next(),
      indexGeneration: .initial.next().next(),
      contentRevision: .initial.next().next().next()
    )

    #expect(identity.workspaceID == WorkspaceID("workspace-1"))
    #expect(identity.workspaceTabID == WorkspaceTabID("tab-1"))
    #expect(identity.rootPath == "/tmp/project")
    #expect(identity.sourcePaneContentID == PaneContentID("pane-1"))
    #expect(identity.rootGeneration == FileTreeContextGeneration(1))
    #expect(identity.indexGeneration == FileSearchIndexGeneration(2))
    #expect(identity.contentRevision == FileSearchContentRevision(3))
  }

  @Test
  func generationsIncrementAndCompareByRawValue() {
    #expect(FileSearchIndexGeneration.initial.next() == FileSearchIndexGeneration(1))
    #expect(FileSearchContentRevision.initial.next() == FileSearchContentRevision(1))
    #expect(FileSearchQueryGeneration.initial.next() > .initial)
  }

  @Test
  func recordCarriesMetadataOnlySearchIdentity() throws {
    let record = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Sources/AppView.swift",
      kind: .file,
      byteSize: 128,
      modificationDate: Date(timeIntervalSince1970: 10),
      generation: .initial.next()
    )

    #expect(record.id.rawValue == "Sources/AppView.swift")
    #expect(record.rootPath == "/tmp/project")
    #expect(record.absolutePath == "/tmp/project/Sources/AppView.swift")
    #expect(record.relativePath == "Sources/AppView.swift")
    #expect(record.basename == "AppView.swift")
    #expect(record.kind == .file)
    #expect(record.byteSize == 128)
    #expect(record.modificationDate == Date(timeIntervalSince1970: 10))
    #expect(!record.isHidden)
    #expect(!record.isStaticNoise)
    #expect(record.normalizedName == "appview.swift")
    #expect(record.normalizedRelativePath == "sources/appview.swift")
    #expect(record.generation == FileSearchIndexGeneration(1))
  }

  @Test
  func recordIDsPreserveDistinctNormalizedRelativePathIdentity() throws {
    let uppercase = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/README.md",
      kind: .file
    )
    let titlecase = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Readme.md",
      kind: .file
    )
    let accented = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/résumé.md",
      kind: .file
    )
    let plain = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/resume.md",
      kind: .file
    )

    #expect(uppercase.id != titlecase.id)
    #expect(accented.id != plain.id)
    #expect(accented.normalizedRelativePath == plain.normalizedRelativePath)
  }

  @Test
  func recordsRejectNonLocalOrOutsideRootPaths() {
    #expect(throws: FileTreePathValidationError.remotePath) {
      try FileSearchRecord(rootPath: "/tmp/project", absolutePath: "ssh://prod/srv/app.log", kind: .file)
    }
    #expect(throws: FileTreePathValidationError.remotePath) {
      try FileSearchRecord(rootPath: "/tmp/project", absolutePath: "user@prod:/srv/app.log", kind: .file)
    }
    #expect(throws: FileTreePathValidationError.relativePath) {
      try FileSearchRecord(rootPath: "/tmp/project", absolutePath: "Sources/App.swift", kind: .file)
    }
    #expect(throws: FileTreePathValidationError.nulByte) {
      try FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/a\u{0}b", kind: .file)
    }
    #expect(throws: FileTreePathValidationError.malformedPath) {
      try FileSearchRecord(rootPath: "/tmp/project", absolutePath: "file:///tmp/app.log", kind: .file)
    }
    #expect(throws: FileTreePathValidationError.outsideRoot) {
      try FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/other/App.swift", kind: .file)
    }
  }

  @Test
  func statusValuesCarryExplicitUnavailableAndFailureReasons() throws {
    let summary = FileSearchIndexSummary(
      indexedCount: 10,
      skippedCount: 2,
      limitedCount: 1,
      maxDepthVisited: 4,
      elapsedMilliseconds: 250,
      limitReasons: [.recordCount, .depth]
    )

    #expect(FileSearchIndexStatus.idle == .idle)
    #expect(FileSearchIndexStatus.queued == .queued)
    #expect(FileSearchIndexStatus.indexing(summary) == .indexing(summary))
    #expect(FileSearchIndexStatus.ready(summary) == .ready(summary))
    #expect(FileSearchIndexStatus.stale(summary) == .stale(summary))
    #expect(FileSearchIndexStatus.limited(summary) == .limited(summary))
    #expect(FileSearchIndexStatus.failed(.failedIndexing, summary) == .failed(.failedIndexing, summary))
    #expect(FileSearchIndexStatus.unavailable(.remoteUnavailable) == .unavailable(.remoteUnavailable))
  }

  @Test
  func contractsRoundTripThroughCodable() throws {
    let identity = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial.next(),
      indexGeneration: .initial.next(),
      contentRevision: .initial.next()
    )
    let record = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/README.md",
      kind: .file,
      byteSize: 64,
      generation: .initial.next()
    )
    let result = FileSearchResult(
      record: record,
      score: 100,
      matchedRanges: [FileSearchMatchRange(location: 0, length: 6)]
    )
    let state = FileSearchSnapshot(
      identity: identity,
      requestIdentity: FileSearchRequestIdentity(rootIdentity: identity, queryGeneration: .initial.next()),
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      query: FileSearchQuery(rawText: "readme"),
      results: [result]
    )

    let data = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(FileSearchSnapshot.self, from: data)

    #expect(decoded == state)
  }

  @Test
  func snapshotIdentityDerivesFromRequestIdentity() throws {
    let staleIdentity = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/stale",
      sourcePaneContentID: "pane-1"
    )
    let currentIdentity = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/current",
      sourcePaneContentID: "pane-1"
    )
    let requestIdentity = FileSearchRequestIdentity(rootIdentity: currentIdentity)

    let snapshot = FileSearchSnapshot(
      identity: staleIdentity,
      requestIdentity: requestIdentity,
      status: .ready(FileSearchIndexSummary()),
      query: FileSearchQuery(rawText: "readme"),
      results: []
    )

    #expect(snapshot.identity == currentIdentity)
    #expect(snapshot.requestIdentity.rootIdentity == currentIdentity)
  }
}
