import AppKit
import CryptoKit
import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarReviewFingerprintTests: XCTestCase {
  func testCanMarkReviewedAgreesWithFingerprintAvailability() {
    func file(hunks: [DiffHunk]?, fallback: DiffFallback?) -> DiffFile {
      DiffFile(fileID: "f", displayPath: "f", oldDisplayPath: nil, status: .modified,
        stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: hunks, fallback: fallback)
    }
    let withHunk = file(hunks: [DiffHunk(hunkID: "h", header: "@@ -0,0 +1 @@",
      oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 1),
      lines: [DiffLine(lineID: "l", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: "x")])],
      fallback: nil)
    let patch = DiffFallback.boundedRawPatch(content: "p", availableBytes: 1, totalBytes: 1, isTruncated: false)
    let cases: [[DiffFile]] = [
      [], [withHunk], [file(hunks: [], fallback: nil)], [file(hunks: nil, fallback: nil)],
      [file(hunks: nil, fallback: .unavailable(reason: "r"))],
      [file(hunks: nil, fallback: .metadataOnly(reason: "mode"))],
      [file(hunks: nil, fallback: patch)],
      [withHunk, file(hunks: [], fallback: nil)],
    ]
    for files in cases {
      XCTAssertEqual(GitSidebarDiffState.canFingerprint(files), GitSidebarDiffState.reviewFingerprint(files) != nil)
    }
  }

  func testReviewFingerprintKeepsTheLengthPrefixedSHA256Digest() {
    let hunk = DiffHunk(hunkID: "h", header: "@@ -1,2 +1,2 @@ é",
      oldRange: DiffRange(start: 1, count: 2), newRange: DiffRange(start: 1, count: 2), lines: [
        DiffLine(lineID: "a", kind: .context, oldLineNumber: 1, newLineNumber: 1, content: "plain"),
        DiffLine(lineID: "b", kind: .deletion, oldLineNumber: 2, newLineNumber: nil, content: "日本語 🙂"),
        DiffLine(lineID: "c", kind: .addition, oldLineNumber: nil, newLineNumber: 2, content: ""),
      ])
    let file = DiffFile(fileID: "f", displayPath: "dir/ünï.swift", oldDisplayPath: "old.swift", status: .renamed,
      stats: DiffStats(additions: 1, deletions: 1), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [hunk], fallback: nil)
    // The digest as first written: every field is "<utf8 count>:<bytes>", built through Data copies.
    var digest = SHA256()
    func append(_ field: String) {
      digest.update(data: Data("\(field.utf8.count):".utf8))
      digest.update(data: Data(field.utf8))
    }
    append(file.displayPath)
    append(file.oldDisplayPath ?? "")
    append(file.status.rawValue)
    append(hunk.header)
    for line in hunk.lines {
      append(line.kind.rawValue)
      append(line.oldLineNumber.map(String.init) ?? "")
      append(line.newLineNumber.map(String.init) ?? "")
      append(line.content)
    }
    let expected = digest.finalize().map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(GitSidebarDiffState.reviewFingerprint(file), expected)
  }

  func testMarkingAllReviewedReadsUpToFourFilesAtOnce() async {
    let state = GitSidebarDiffState()
    let paths = (1...6).map { "file-\($0)" }
    let repositoryID = GitRepositoryID(root: "/test")
    let snapshot = GitRepositorySnapshot(repositoryID: repositoryID, displayName: "test",
      workingTree: GitWorkingTreeSnapshot(changedFiles: paths.map { GitChangedFile(path: $0) }),
      availability: GitRepositoryAvailability(state: .available))
    let context = GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: "/test", cwdSource: .shellReported, terminalProviderGeneration: 1,
      repositoryID: repositoryID, repoRoot: "/test", pathKind: .directory, snapshot: snapshot,
      resolvedAt: Date(), requestID: GitRequestID("request"), contextGeneration: 1)
    let file = DiffFile(fileID: "f", displayPath: "f", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: nil, fallback: .metadataOnly(reason: "mode"))
    var held: [CheckedContinuation<Void, Never>] = []
    var mostHeld = 0
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in
      await withCheckedContinuation {
        held.append($0)
        mostHeld = max(mostHeld, held.count)
      }
      return file
    })
    await state.reload(context: context, provider: provider)

    state.markAllReviewed(provider: provider)
    for _ in 0..<500 where held.count < 4 { await Task.yield() }
    XCTAssertEqual(held.count, 4)
    for _ in 0..<1_000 where state.isMarkingAllReviewed {
      if !held.isEmpty { held.removeFirst().resume() }
      await Task.yield()
    }

    XCTAssertFalse(state.isMarkingAllReviewed)
    XCTAssertEqual(mostHeld, 4)
    XCTAssertEqual(state.reviewedPaths, Set(paths))
  }

  func testDiffTextViewClipsBackgroundDrawingToGraphicsContextClipRect() {
    let lines = (1...2_000).map { index in
      DiffLine(
        lineID: "l:\(index)", kind: .addition, oldLineNumber: nil, newLineNumber: index,
        content: "2026-12-13T12:00:00Z INFO diff-scroll-clip-test line \(index)")
    }
    let hunk = DiffHunk(
      hunkID: "h0", header: "@@ -0,0 +1,2000 @@",
      oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 2_000),
      lines: lines)
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk])
    let size = view.size(for: 760)
    view.frame = NSRect(origin: .zero, size: size)
    XCTAssertGreaterThan(size.height, 20_000)

    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 760, pixelsHigh: 600, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    // Shift the context so the tile at y 10,000 lands inside the bitmap; a clip outside it has no box.
    context.cgContext.translateBy(x: 0, y: -10_000)
    let clip = CGRect(x: 0, y: 10_000, width: 760, height: 600)
    context.cgContext.clip(to: clip)
    var painted: [NSRect] = []
    view.drawBackgroundRectForTesting = { painted.append($0) }
    // Simulate NSTextView passing its full bounds while Core Graphics clips to the viewport tile.
    view.drawBackground(in: view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    XCTAssertEqual(painted, [clip], "the background paints the clip tile, not the 20,000 pt bounds")
  }

  func testLargeDiffUsesNonContiguousLayoutForFastInitialOpen() {
    let lines = (1...6_000).map { index in
      DiffLine(
        lineID: "l:\(index)", kind: .addition, oldLineNumber: nil, newLineNumber: index,
        content: "2026-12-13T12:00:00Z INFO non-contiguous-open-test line \(index)")
    }
    let hunk = DiffHunk(
      hunkID: "h0", header: "@@ -0,0 +1,6000 @@",
      oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 6_000),
      lines: lines)
    let view = GitSidebarDiffTextView()
    let started = ContinuousClock.now
    view.update(hunks: [hunk])
    let size = view.size(for: 520)
    let elapsed = ContinuousClock.now - started
    XCTAssertEqual(view.layoutManager?.allowsNonContiguousLayout, true)
    XCTAssertGreaterThan(size.height, 60_000)
    XCTAssertLessThan(elapsed, .milliseconds(250))
  }
}
