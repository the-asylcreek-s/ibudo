import Darwin
import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("FileSearchQueryServiceSwiftPMTests")
struct FileSearchQueryServiceSwiftPMTests {
  @Test
  func ranksExactPrefixAndFuzzyMatches() async throws {
    let root = try Self.root()
    let records = try [
      Self.record("Sources/Needle"),
      Self.record("NeedleKit/Other.swift"),
      Self.record("Sources/NestedLine.swift"),
    ]

    let result = try await FileSearchQueryService().query(
      records: records,
      root: root,
      query: FileSearchQuery(rawText: "Needle"),
      limit: 20
    )

    #expect(result.results.map(\.record.relativePath) == [
      "Sources/Needle", "NeedleKit/Other.swift", "Sources/NestedLine.swift",
    ])
    #expect(result.results.map(\.score) == [1_400, 1_000, 100])
  }

  @Test
  func filtersHiddenAndStaticNoiseRecordsDefensively() async throws {
    let result = try await FileSearchQueryService().query(
      records: try [
        Self.record("Sources/Visible.swift"),
        Self.record(".private/Visible.swift"),
        Self.record("node_modules/Visible.swift"),
      ],
      root: Self.root(),
      query: FileSearchQuery(rawText: "Visible"),
      limit: 20
    )

    #expect(result.results.map(\.record.relativePath) == ["Sources/Visible.swift"])
  }

  @Test
  func usesRelativePathThenRecordIdentityForDeterministicTies() async throws {
    let result = try await FileSearchQueryService().query(
      records: try [Self.record("z/Foo.swift"), Self.record("a/Foo.swift")],
      root: Self.root(),
      query: FileSearchQuery(rawText: "Foo.swift"),
      limit: 20
    )

    #expect(result.results.map(\.record.relativePath) == ["a/Foo.swift", "z/Foo.swift"])
  }

  @Test
  func tiesPreferTheNewestModificationThenTheShorterPath() async throws {
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)
    func paths(_ records: [FileSearchRecord]) async throws -> [String] {
      try await FileSearchQueryService().query(
        records: records, root: Self.root(), query: FileSearchQuery(rawText: "Foo.swift"),
        limit: 20
      ).results.map(\.record.relativePath)
    }

    #expect(
      try await paths([
        Self.record("a/Foo.swift", modified: old), Self.record("z/Foo.swift", modified: new),
      ]) == ["z/Foo.swift", "a/Foo.swift"])
    #expect(
      try await paths([Self.record("a/b/Foo.swift"), Self.record("z/Foo.swift")])
        == ["z/Foo.swift", "a/b/Foo.swift"])
  }

  @Test
  func capsRequestedLimitWithPolicyLimit() async throws {
    let records = try (0..<250).map { try Self.record("File-\($0).swift") }

    let result = try await FileSearchQueryService().query(
      records: records,
      root: Self.root(),
      query: FileSearchQuery(rawText: "", includeHidden: true, includeStaticNoise: true),
      limit: 10_000
    )

    #expect(result.results.count == FileSearchPolicy.defaultQueryLimit)
  }

  @Test
  func observesCancellationDuringCandidateProcessing() async throws {
    let records = try (0..<10_000).map { try Self.record("Sources/File-\($0).swift") }
    let (processingStarted, processingStartedContinuation) = AsyncStream<Void>.makeStream()
    let releaseProcessing = DispatchSemaphore(value: 0)
    let service = FileSearchQueryService()
    let task = Task {
      try await service.queryForTesting(
        records: records,
        root: Self.root(),
        query: FileSearchQuery(rawText: "File"),
        limit: 20,
        synchronization: FileSearchQueryTestSynchronization(
          candidateProcessingDidStart: {
            processingStartedContinuation.yield()
            releaseProcessing.wait()
          }
        )
      )
    }
    for await _ in processingStarted {
      break
    }
    task.cancel()
    releaseProcessing.signal()

    await #expect(throws: CancellationError.self) {
      try await task.value
    }
  }

  @Test
  func observesCancellationAfterRankingFinishes() async throws {
    let records = try (0..<10_000).map { try Self.record("Sources/File-\($0).swift") }
    let (rankingFinished, rankingFinishedContinuation) = AsyncStream<Void>.makeStream()
    let releaseRanking = DispatchSemaphore(value: 0)
    let service = FileSearchQueryService()
    let task = Task {
      try await service.queryForTesting(
        records: records,
        root: Self.root(),
        query: FileSearchQuery(rawText: "File"),
        limit: 20,
        synchronization: FileSearchQueryTestSynchronization(
          rankingDidFinish: {
            rankingFinishedContinuation.yield()
            releaseRanking.wait()
          }
        )
      )
    }
    for await _ in rankingFinished {
      break
    }
    task.cancel()
    releaseRanking.signal()

    await #expect(throws: CancellationError.self) {
      try await task.value
    }
  }

  @Test
  @MainActor
  func executesCandidateProcessingOffMainThread() async throws {
    let (executionThreads, executionThreadsContinuation) = AsyncStream<Bool>.makeStream()
    let service = FileSearchQueryService()

    _ = try await service.queryForTesting(
      records: [Self.record("README.md")],
      root: Self.root(),
      query: FileSearchQuery(rawText: "README"),
      limit: 20,
      synchronization: FileSearchQueryTestSynchronization(
        candidateProcessingDidStart: {
          executionThreadsContinuation.yield(pthread_main_np() != 0)
        }
      )
    )

    for await ranOnMainThread in executionThreads {
      #expect(ranOnMainThread == false)
      break
    }
  }

  private static func root() throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/workspace",
      sourcePaneContentID: "pane-1",
      rootGeneration: .initial
    )
  }

  private static func record(
    _ relativePath: String, modified: Date? = nil
  ) throws -> FileSearchRecord {
    try FileSearchRecord(
      rootPath: "/workspace",
      absolutePath: "/workspace/\(relativePath)",
      kind: .file,
      modificationDate: modified
    )
  }
}
