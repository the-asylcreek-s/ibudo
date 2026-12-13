import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class GitUntrackedRemoteReadSwiftPMTests: XCTestCase {
  private let repositoryID = GitRepositoryID(root: "/remote/repo", endpoint: .local)

  func testRemoteChunksPipelineAndKeepOrder() async throws {
    let lines = (0..<30_000).map { "line \($0)\n" }.joined()
    let files = LatencyFiles(content: Data(lines.utf8))
    let loader = GitUntrackedDiffLoader(files: files)
    let stats = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    XCTAssertEqual(stats, DiffStats(additions: 30_000, deletions: 0))
    let reads = await files.snapshot()
    XCTAssertGreaterThan(reads.maxInFlight, 1)
    XCTAssertLessThanOrEqual(reads.maxInFlight, 4)
    let chunk = Int64(GitRemoteLimits.chunkBytes)
    XCTAssertEqual(
      reads.offsets.sorted(), Array(stride(from: Int64(0), to: Int64(lines.utf8.count), by: Int(chunk))),
      "Every chunk is read exactly once, with no trailing empty read")
  }

  func testDiffContentIsAssembledInFileOrder() async throws {
    let lines = (0..<30_000).map { "line \($0)\n" }.joined()
    let files = LatencyFiles(content: Data(lines.utf8))
    let file = try await GitUntrackedDiffLoader(files: files).load(
      repositoryID: repositoryID, path: "big.txt", generation: 1, fileIndex: 0,
      byteLimit: 2 * 1_024 * 1_024)
    let rendered = try XCTUnwrap(file.hunks?.first?.lines)
    XCTAssertEqual(rendered.count, 30_000)
    XCTAssertEqual(rendered.first?.content, "line 0")
    XCTAssertEqual(rendered.last?.content, "line 29999")
  }

  func testBinaryFileStopsReadingEarly() async throws {
    var content = Data(repeating: 65, count: 20 * GitRemoteLimits.chunkBytes)
    content[10] = 0
    let files = LatencyFiles(content: content)
    let stats = try await GitUntrackedDiffLoader(files: files).statistics(
      repositoryID: repositoryID, path: "blob.bin", byteLimit: nil)
    XCTAssertEqual(stats, DiffStats(additions: 0, deletions: 0))
    let reads = await files.snapshot()
    XCTAssertLessThanOrEqual(reads.offsets.count, 5, "At most the window is read past the hit")
  }

  func testFileShrinkingAfterStatStillCountsWhatIsThere() async throws {
    let files = LatencyFiles(content: Data("a\nb\nc\n".utf8), reportedSize: 300_000)
    let stats = try await GitUntrackedDiffLoader(files: files).statistics(
      repositoryID: repositoryID, path: "short.txt", byteLimit: nil)
    XCTAssertEqual(stats, DiffStats(additions: 3, deletions: 0))
  }

  func testStatisticsAreCachedBySizeAndModificationTime() async throws {
    let files = LatencyFiles(content: Data(repeating: 10, count: 100_000))
    let loader = GitUntrackedDiffLoader(files: files)
    let first = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    let afterFirst = await files.snapshot().offsets.count
    XCTAssertGreaterThan(afterFirst, 0)

    let repeated = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    XCTAssertEqual(repeated, first)
    let afterRepeat = await files.snapshot().offsets.count
    XCTAssertEqual(afterRepeat, afterFirst, "Unchanged size and mtime must not stream again")

    await files.setModTime(2)
    _ = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    let afterTouch = await files.snapshot().offsets.count
    XCTAssertGreaterThan(afterTouch, afterRepeat, "A new mtime invalidates the entry")

    await files.setContent(Data(repeating: 10, count: 120_000))
    _ = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    let afterResize = await files.snapshot().offsets.count
    XCTAssertGreaterThan(afterResize, afterTouch, "A new size invalidates the entry")

    await files.setKind(.missing)
    _ = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    await files.setKind(.regular)
    _ = try await loader.statistics(
      repositoryID: repositoryID, path: "big.txt", byteLimit: 2 * 1_024 * 1_024)
    let afterReappearing = await files.snapshot().offsets.count
    XCTAssertGreaterThan(afterReappearing, afterResize, "A vanished file drops its entry")
  }

  func testBackendWithoutModificationTimeIsNeverCached() async throws {
    let files = LatencyFiles(content: Data(repeating: 10, count: 100_000), modTime: nil)
    let loader = GitUntrackedDiffLoader(files: files)
    _ = try await loader.statistics(repositoryID: repositoryID, path: "a", byteLimit: nil)
    let afterFirst = await files.snapshot().offsets.count
    _ = try await loader.statistics(repositoryID: repositoryID, path: "a", byteLimit: nil)
    let afterSecond = await files.snapshot().offsets.count
    XCTAssertEqual(afterSecond, afterFirst * 2)
  }
}

/// A one-file remote whose reads take time, so overlapping reads are observable.
private actor LatencyFiles: GitRepositoryFiles {
  struct Snapshot { var offsets: [Int64] = []; var maxInFlight = 0 }
  private var content: Data
  private var reportedSize: Int64?
  private var modTime: Int64?
  private var kind = GitRepositoryFileInfo.Kind.regular
  private var recorded = Snapshot()
  private var inFlight = 0

  init(content: Data, reportedSize: Int64? = nil, modTime: Int64? = 1) {
    self.content = content
    self.reportedSize = reportedSize
    self.modTime = modTime
  }

  func snapshot() -> Snapshot { recorded }
  func setModTime(_ value: Int64) { modTime = value }
  func setContent(_ value: Data) { content = value }
  func setKind(_ value: GitRepositoryFileInfo.Kind) { kind = value }

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    GitRepositoryFileInfo(
      kind: kind, size: reportedSize ?? Int64(content.count), modTimeNS: modTime)
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int)
    async throws -> Data
  {
    recorded.offsets.append(offset)
    inFlight += 1
    recorded.maxInFlight = max(recorded.maxInFlight, inFlight)
    // Earlier offsets answer last, so only ordered consumption keeps the content straight.
    try await Task.sleep(for: .milliseconds(offset == 0 ? 20 : 5))
    inFlight -= 1
    guard offset < Int64(content.count) else { return Data() }
    return content.subdata(in: Int(offset)..<min(content.count, Int(offset) + maxBytes))
  }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool { false }
}
