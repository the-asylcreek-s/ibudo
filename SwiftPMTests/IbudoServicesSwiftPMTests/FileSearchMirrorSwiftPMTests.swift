import Darwin
import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("FileSearchMirrorSwiftPMTests")
struct FileSearchMirrorSwiftPMTests {
  @Test
  func ranksExactPrefixAndFuzzyMatches() async throws {
    let mirror = FileSearchMirror(records: try [
      Self.record("Sources/Needle"),
      Self.record("NeedleKit/Other.swift"),
      Self.record("Sources/NestedLine.swift"),
    ])

    let result = try await mirror.query(FileSearchQuery(rawText: "Needle"), limit: 20)

    #expect(result.results.map(\.record.relativePath) == [
      "Sources/Needle", "NeedleKit/Other.swift", "Sources/NestedLine.swift",
    ])
    #expect(result.results.map(\.score) == [1_400, 1_000, 100])
  }

  @Test
  func filtersHiddenAndStaticNoiseRecordsDefensively() async throws {
    let mirror = FileSearchMirror(records: try [
      Self.record("Sources/Visible.swift"),
      Self.record(".private/Visible.swift"),
      Self.record("node_modules/Visible.swift"),
    ])

    let result = try await mirror.query(FileSearchQuery(rawText: "Visible"), limit: 20)

    #expect(result.results.map(\.record.relativePath) == ["Sources/Visible.swift"])
  }

  @Test
  func usesRelativePathThenRecordIdentityForDeterministicTies() async throws {
    let mirror = FileSearchMirror(records: try [Self.record("z/Foo.swift"), Self.record("a/Foo.swift")])

    let result = try await mirror.query(FileSearchQuery(rawText: "Foo.swift"), limit: 20)

    #expect(result.results.map(\.record.relativePath) == ["a/Foo.swift", "z/Foo.swift"])
  }

  @Test
  func tiesPreferTheNewestModificationThenTheShorterPath() async throws {
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)
    func paths(_ records: [FileSearchRecord]) async throws -> [String] {
      try await FileSearchMirror(records: records)
        .query(FileSearchQuery(rawText: "Foo.swift"), limit: 20).results.map(\.record.relativePath)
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
    let mirror = FileSearchMirror(records: try (0..<250).map { try Self.record("File-\($0).swift") })

    let result = try await mirror.query(
      FileSearchQuery(rawText: "", includeHidden: true, includeStaticNoise: true), limit: 10_000)

    #expect(result.results.count == FileSearchPolicy.defaultQueryLimit)
  }

  @Test
  func filesOnlyDropsFolders() async throws {
    let mirror = FileSearchMirror(records: try [
      Self.record("Sources/Foo", kind: .directory), Self.record("Sources/Foo.swift"),
    ])
    let query = FileSearchQuery(rawText: "Foo")

    #expect(try await mirror.query(query, limit: 20).results.count == 2)
    #expect(
      try await mirror.query(query, limit: 20, filesOnly: true).results.map(\.record.relativePath)
        == ["Sources/Foo.swift"])
  }

  @Test
  func replaceSwapsTheSnapshotAndBumpsTheRevision() async throws {
    let mirror = FileSearchMirror()
    let query = FileSearchQuery(rawText: "Foo")
    let empty = try await mirror.query(query, limit: 20)
    #expect(empty.revision == 0)
    #expect(empty.results.isEmpty)

    let first = await mirror.replace(records: try [Self.record("A/Foo.swift")])
    let second = await mirror.replace(records: try [Self.record("B/Foo.swift")])

    #expect(second > first)
    let result = try await mirror.query(query, limit: 20)
    #expect(result.revision == second)
    #expect(result.results.map(\.record.relativePath) == ["B/Foo.swift"])
  }

  @Test
  func searchableFilesLooksUpRelativePathsAndSkipsHiddenOnes() async throws {
    let mirror = FileSearchMirror(records: try [
      Self.record("a/One.swift"), Self.record(".hidden/Two.swift"), Self.record("c/Three.swift"),
    ])

    let found = try await mirror.searchableFiles(
      atRelativePaths: ["a/One.swift", ".hidden/Two.swift", "missing.swift"])

    #expect(found.map(\.relativePath) == ["a/One.swift"])
    #expect(try await mirror.searchableFiles(atRelativePaths: []).isEmpty)
  }

  @Test
  func observesCancellationDuringCandidateProcessing() async throws {
    let records = try (0..<10_000).map { try Self.record("Sources/File-\($0).swift") }
    let (processingStarted, processingStartedContinuation) = AsyncStream<Void>.makeStream()
    let releaseProcessing = DispatchSemaphore(value: 0)
    let mirror = FileSearchMirror(
      records: records,
      hooks: .init(candidateProcessingDidStart: {
        processingStartedContinuation.yield()
        releaseProcessing.wait()
      }))
    let task = Task { try await mirror.query(FileSearchQuery(rawText: "File"), limit: 20) }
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
    let mirror = FileSearchMirror(
      records: records,
      hooks: .init(rankingDidFinish: {
        rankingFinishedContinuation.yield()
        releaseRanking.wait()
      }))
    let task = Task { try await mirror.query(FileSearchQuery(rawText: "File"), limit: 20) }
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
    let mirror = FileSearchMirror(
      records: [try Self.record("README.md")],
      hooks: .init(candidateProcessingDidStart: {
        executionThreadsContinuation.yield(pthread_main_np() != 0)
      }))

    _ = try await mirror.query(FileSearchQuery(rawText: "README"), limit: 20)

    for await ranOnMainThread in executionThreads {
      #expect(ranOnMainThread == false)
      break
    }
  }

  /// Builds the fixture in memory with the scanner's trusted initializer; no wall-clock assertion.
  @Test
  func ranksAHundredThousandPathsAndKeepsTheLimit() async throws {
    let records = (0..<100_000).map { index in
      let relative = "pkg\(index % 500)/dir\(index % 37)/File\(index).swift"
      return FileSearchRecord(
        validatedRootPath: "/workspace", absolutePath: "/workspace/\(relative)",
        relativePath: relative, basename: "File\(index).swift", kind: .file,
        isHidden: false, isStaticNoise: false)
    }
    let mirror = FileSearchMirror(records: records)

    let result = try await mirror.query(FileSearchQuery(rawText: "File9999"), limit: 20)

    #expect(result.results.count == 20)
    #expect(result.results.first?.record.basename == "File9999.swift")
  }

  private static func record(
    _ relativePath: String, modified: Date? = nil, kind: FileTreeEntryKind = .file
  ) throws -> FileSearchRecord {
    try FileSearchRecord(
      rootPath: "/workspace",
      absolutePath: "/workspace/\(relativePath)",
      kind: kind,
      modificationDate: modified
    )
  }
}
