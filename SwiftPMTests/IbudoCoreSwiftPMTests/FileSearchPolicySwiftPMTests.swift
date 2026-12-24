import Foundation
import IbudoCore
import Testing

@Suite("FileSearchPolicySwiftPMTests")
struct FileSearchPolicySwiftPMTests {
  @Test
  func hiddenFlagReusesTheFileTreePolicy() throws {
    let records = try [
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/.env", kind: .file),
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/.config/settings.json", kind: .file),
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/node_modules", kind: .directory),
    ]

    #expect(records[0].isHidden)
    #expect(records[1].isHidden)
    #expect(!records[2].isHidden)
  }

  @Test
  func queryLimitDefaultsToTwoHundredAndClampsUnsafeValues() {
    #expect(FileSearchPolicy.defaultQueryLimit == 200)
    #expect(FileSearchQuery(rawText: "app").limit == 200)
    #expect(FileSearchQuery(rawText: "app", limit: 25).limit == 25)
    #expect(FileSearchQuery(rawText: "app", limit: 0).limit == 200)
    #expect(FileSearchQuery(rawText: "app", limit: -50).limit == 200)
    #expect(FileSearchQuery(rawText: "app", limit: 10_000).limit == 200)
  }

  @Test
  func queryNormalizationSupportsPathLookupWithoutReadingContents() {
    let query = FileSearchQuery(rawText: "  Sources/App View.SWIFT  ")

    #expect(query.rawText == "  Sources/App View.SWIFT  ")
    #expect(query.normalizedText == "sources/app view.swift")
    #expect(query.normalizedWords == ["sources", "app", "view", "swift"])
  }

  @Test
  func rankingInputsDetectExactBasenamePathPrefixWordPrefixAndFuzzyPath() throws {
    let record = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/Sources/AppViewController.swift",
      kind: .file
    )

    #expect(
      FileSearchPolicy.rankSignals(
        record: record,
        query: FileSearchQuery(rawText: "AppViewController.swift")
      ).exactBasenameMatch
    )
    #expect(
      FileSearchPolicy.rankSignals(
        record: record,
        query: FileSearchQuery(rawText: "Sources/App")
      ).relativePathPrefixMatch
    )
    #expect(
      FileSearchPolicy.rankSignals(
        record: record,
        query: FileSearchQuery(rawText: "view")
      ).wordPrefixMatch
    )
    #expect(
      FileSearchPolicy.rankSignals(
        record: record,
        query: FileSearchQuery(rawText: "savc")
      ).fuzzyPathMatch
    )
  }

  @Test
  func scoreRequiresEveryWordToMatchAnywhereInThePath() throws {
    let record = try FileSearchRecord(
      rootPath: "/tmp/project",
      absolutePath: "/tmp/project/IbudoCommands/RootSearch/PaletteScope.swift", kind: .file)
    func score(_ text: String) -> Int {
      FileSearchPolicy.score(record: record, query: FileSearchQuery(rawText: text))
    }

    #expect(score("palette scope") > 0)
    #expect(score("scope palette") > 0)
    #expect(score("palette zzzz") == 0)
    // A one-character word is dropped, so it neither matches nor rejects.
    #expect(score("palette z") == score("palette"))
    #expect(score("p s") == 0)
  }

  @Test
  func multiWordQueriesScoreByWordsWhenThePathSpellsThePhrase() throws {
    let record = try FileSearchRecord(
      rootPath: "/tmp/project", absolutePath: "/tmp/project/My Project/foo/bar.swift", kind: .file)
    func score(_ text: String) -> Int {
      FileSearchPolicy.score(record: record, query: FileSearchQuery(rawText: text))
    }

    #expect(score("my bar") == (score("my") + score("bar")) / 2)
  }

  @Test
  func visibleRecordsFollowTheHiddenQueryFlag() throws {
    let records = try [
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/README.md", kind: .file),
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/.env", kind: .file),
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/.config/settings.json", kind: .file),
      FileSearchRecord(rootPath: "/tmp/project", absolutePath: "/tmp/project/node_modules", kind: .directory),
    ]

    #expect(
      FileSearchPolicy.visibleRecords(records, query: FileSearchQuery(rawText: "read")).map(\.basename)
        == ["README.md", "node_modules"])
    #expect(
      FileSearchPolicy.visibleRecords(
        records,
        query: FileSearchQuery(rawText: "read", includeHidden: true)
      ).map(\.relativePath) == ["README.md", ".env", ".config/settings.json", "node_modules"]
    )
  }

  @Test
  func staleChecksRejectMismatchedRootTabPaneGenerationQueryOrContentRevision() throws {
    let root = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial.next(),
      indexGeneration: .initial.next(),
      contentRevision: .initial.next()
    )
    let current = FileSearchRequestIdentity(rootIdentity: root, queryGeneration: .initial.next())

    #expect(!FileSearchPolicy.isStale(resultFor: current, current: current))
    #expect(FileSearchPolicy.isStale(resultFor: try current.withRootPath("/tmp/other"), current: current))
    #expect(FileSearchPolicy.isStale(resultFor: current.withWorkspaceTabID("tab-2"), current: current))
    #expect(FileSearchPolicy.isStale(resultFor: current.withSourcePaneContentID("pane-2"), current: current))
    #expect(FileSearchPolicy.isStale(resultFor: current.withRootGeneration(.initial), current: current))
    #expect(FileSearchPolicy.isStale(resultFor: current.withIndexGeneration(.initial), current: current))
    #expect(FileSearchPolicy.isStale(resultFor: current.withQueryGeneration(.initial), current: current))
    #expect(FileSearchPolicy.isStale(resultFor: current.withContentRevision(.initial), current: current))
  }
}
