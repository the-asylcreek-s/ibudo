import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class GitSidebarUntrackedStatisticsLimitSwiftPMTests: XCTestCase {
  func testPassCountsOnlyTheLimitAndAnUnchangedSecondPassReadsNothing() async throws {
    let limit = GitWorkingTreeDiffService.sidebarUntrackedStatisticsLimit
    let paths = (0..<(limit * 3)).map { "build/o\($0).o" }
    let files = CountingFiles()
    let service = GitWorkingTreeDiffService(untrackedLoader: GitUntrackedDiffLoader(files: files))
    let request = GitWorkingTreeDiffRequest(
      repoRoot: "/repo", paneContentID: PaneContentID("pane"), requestID: GitRequestID("request"),
      documentID: "document", generation: 1,
      workingTree: GitWorkingTreeSnapshot(
        changedFiles: paths.map {
          GitChangedFile(path: $0, status: .untracked, unstagedState: .untracked, bucket: .untracked)
        }),
      statusIdentity: GitWorkingTreeStatusIdentity("status"))

    let first = try await service.acquireSidebarStatistics(request)
    let afterFirst = files.counts()
    XCTAssertEqual(afterFirst.stats, limit)
    XCTAssertGreaterThan(afterFirst.reads, 0)
    XCTAssertEqual(Set(first.keys), Set(paths.prefix(limit)))

    _ = try await service.acquireSidebarStatistics(request)
    let afterSecond = files.counts()
    XCTAssertEqual(afterSecond.reads, afterFirst.reads, "Unchanged files are not read again")
    XCTAssertEqual(afterSecond.stats, limit * 2, "A refresh stats only the counted files")
  }
}

private final class CountingFiles: GitRepositoryFiles, @unchecked Sendable {
  private let lock = NSLock()
  private var statCount = 0
  private var readCount = 0

  func counts() -> (stats: Int, reads: Int) { lock.withLock { (statCount, readCount) } }

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    lock.withLock { statCount += 1 }
    return GitRepositoryFileInfo(kind: .regular, size: 4, modTimeNS: 1)
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int)
    async throws -> Data
  {
    lock.withLock { readCount += 1 }
    return offset == 0 ? Data("a\nb\n".utf8) : Data()
  }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool { false }
}
