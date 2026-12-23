import AppKit
import IbudoCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarImagePreviewTests: XCTestCase {
  private var window: NSWindow?

  override func tearDown() {
    window?.contentView = nil
    window = nil
    super.tearDown()
  }

  func testReopeningAnImageOnlyChecksItsVersion() async throws {
    let cache = GitImagePreviewCache()
    let data = try encoded(.png, frames: 1)
    var known: [GitImageVersion?] = []
    let source = GitImagePreviewSource(scope: "uncommitted", cache: cache) { _, _, version in
      known.append(version)
      return version == .blob("a") ? .unchanged : .loaded(data, version: .blob("a"))
    }
    let key = source.key(for: file, in: context)

    mount(source)
    try await waitUntil { cache[key] != nil }
    let first = cache[key]?.frame
    window?.contentView = nil
    mount(source)
    try await waitUntil { known.count == 2 }

    XCTAssertEqual(known, [nil, .blob("a")])
    try await waitUntil { cache[key]?.frame === first }
  }

  func testAFailedCheckKeepsTheImageShownUntilTheFileIsGone() async throws {
    struct ConnectionLost: Error {}
    let height = 100
    let cache = GitImagePreviewCache()
    var checks = 0
    let source = GitImagePreviewSource(scope: "uncommitted", cache: cache) { _, _, _ in
      checks += 1
      if checks == 1 { throw ConnectionLost() }
      return .unavailable
    }
    let key = source.key(for: file, in: context)
    cache[key] = GitPreviewImage.decode(try encoded(.png, frames: 1, height: height), version: .blob("a"))

    let hosting = mount(source)
    try await waitUntil { checks == 1 }
    // The binary message that replaces a missing image is a single line.
    XCTAssertGreaterThan(hosting.fittingSize.height, CGFloat(height))
    window?.contentView = nil
    let reopened = mount(source)
    try await waitUntil { cache[key] == nil }
    try await waitUntil { reopened.fittingSize.height < CGFloat(height) }
  }

  func testARefreshReadsAgainAfterEndingTheFirstRead() async throws {
    let cache = GitImagePreviewCache()
    let data = try encoded(.png, frames: 1)
    var reads: [String] = []
    func source(_ revision: String) -> GitImagePreviewSource {
      GitImagePreviewSource(scope: "branch", revision: revision, cache: cache) { _, _, _ in
        reads.append(revision)
        // The first read ends as cancelled, as it does when a refresh replaces its request.
        if revision == "first" { throw CancellationError() }
        return .loaded(data, version: .blob("a"))
      }
    }
    let hosting = mount(source("first"))
    try await waitUntil { reads == ["first"] }

    hosting.rootView = preview(source("second"))
    try await waitUntil { cache[source("second").key(for: self.file, in: self.context)] != nil }

    XCTAssertEqual(reads, ["first", "second"])
  }

  func testAnEditedFileIsReadAgainWhileItsRowStaysOpen() async throws {
    let cache = GitImagePreviewCache()
    let data = try encoded(.png, frames: 1)
    var known: [GitImageVersion?] = []
    let source = GitImagePreviewSource(scope: "uncommitted", cache: cache) { _, _, version in
      known.append(version)
      return .loaded(data, version: .file(size: 1, modTimeNS: Int64(known.count)))
    }
    var context = context
    context.contentChanges = GitContentChangeLog()
    func row() -> GitSidebarImagePreview {
      GitSidebarImagePreview(file: file, context: context, source: source, width: 300)
    }
    let hosting = mount(source)
    hosting.rootView = row()
    try await waitUntil { cache[source.key(for: self.file, in: context)] != nil }
    let reads = known.count

    context.contentChanges?.record(.paths(["other.png"]))
    hosting.rootView = row()
    context.contentChanges?.record(.paths([file.displayPath]))
    hosting.rootView = row()
    try await waitUntil { known.count == reads + 1 }
    XCTAssertNotNil(try XCTUnwrap(known.last))
  }

  func testAChangeDuringAReadWaitsForItToFinish() async throws {
    let cache = GitImagePreviewCache()
    let data = try encoded(.png, frames: 1)
    var known: [GitImageVersion?] = []
    var finishFirstRead: CheckedContinuation<Void, Never>?
    let source = GitImagePreviewSource(scope: "uncommitted", cache: cache) { _, _, version in
      known.append(version)
      if known.count == 1 { await withCheckedContinuation { finishFirstRead = $0 } }
      try Task.checkCancellation()
      return version == .blob("a") ? .unchanged : .loaded(data, version: .blob("a"))
    }
    var context = context
    context.contentChanges = GitContentChangeLog()
    func row() -> GitSidebarImagePreview {
      GitSidebarImagePreview(file: file, context: context, source: source, width: 300)
    }
    let hosting = mount(source)
    hosting.rootView = row()
    try await waitUntil { finishFirstRead != nil }

    // Two polls, each naming every file, while the first read is still running.
    for _ in 0..<2 {
      context.contentChanges?.record(.all)
      hosting.rootView = row()
      hosting.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(known.count, 1)
    finishFirstRead?.resume()
    try await waitUntil { known.count == 2 }

    XCTAssertEqual(known, [nil, .blob("a")])
    XCTAssertNotNil(cache[source.key(for: file, in: context)])
  }

  func testCapturedScopesKeepTheirOwnImages() async throws {
    var provider = GitSidebarDiffProvider.unavailable
    let cache = GitImagePreviewCache()
    provider.images = GitImagePreviewSource(scope: "uncommitted", cache: cache) { _, _, _ in .unchanged }
    var includesWorkingTree: [Bool] = []
    provider.capturedImage = { _, _, flag, _ in
      includesWorkingTree.append(flag)
      return .unchanged
    }
    let document = DiffDocument(documentID: "captured", sourceKey: "commit", generation: 1, files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 0, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled)

    let captured = try XCTUnwrap(provider.readOnly(source: .branch(GitBranchScopeRefs()), direct: false,
      document: document, includesWorkingTree: true).images)
    _ = try await captured.read(context, file, nil)

    XCTAssertEqual(includesWorkingTree, [true])
    XCTAssertTrue(captured.cache === cache)
    XCTAssertNotEqual(captured.key(for: file, in: context), provider.images?.key(for: file, in: context))
  }

  func testOnlyAnimatedFormatsKeepTheirFrames() throws {
    XCTAssertNotNil(GitPreviewImage.decode(try encoded(.gif, frames: 2), version: nil)?.animation)
    XCTAssertNotNil(GitPreviewImage.decode(try encoded(.png, frames: 2), version: nil)?.animation)
    XCTAssertNil(try XCTUnwrap(GitPreviewImage.decode(encoded(.gif, frames: 1), version: nil)).animation)
    // A multi-page TIFF has several images but no animation.
    XCTAssertNil(try XCTUnwrap(GitPreviewImage.decode(encoded(.tiff, frames: 2), version: nil)).animation)
  }

  private let file = DiffFile(
    fileID: "file", displayPath: "image.png", oldDisplayPath: nil, status: .modified,
    stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: true, isGenerated: false,
    sizeClass: .unrenderable, sizeReasons: [.binary], hunks: nil, fallback: nil, lane: .unstaged)

  private let context = GitFocusedRepoContext(
    workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane", sourcePaneTitle: "Terminal",
    sourcePaneIndex: 0, localCWD: "/repo", cwdSource: .shellReported, repositoryID: GitRepositoryID(root: "/repo"),
    repoRoot: "/repo", pathKind: .directory, snapshot: nil, resolvedAt: Date(timeIntervalSince1970: 1),
    requestID: GitRequestID("request"), contextGeneration: 1)

  private func preview(_ source: GitImagePreviewSource) -> GitSidebarImagePreview {
    GitSidebarImagePreview(file: file, context: context, source: source, width: 300)
  }

  @discardableResult
  private func mount(_ source: GitImagePreviewSource) -> NSHostingView<GitSidebarImagePreview> {
    let window = self.window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(rootView: preview(source))
    window.contentView = hosting
    self.window = window
    return hosting
  }

  private func encoded(_ type: UTType, frames: Int, height: Int = 4) throws -> Data {
    let data = NSMutableData()
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
    for index in 0..<frames {
      let bitmap = try XCTUnwrap(CGContext(
        data: nil, width: 4, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      bitmap.setFillColor(red: CGFloat(index), green: 0, blue: 1, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: 4, height: height))
      CGImageDestinationAddImage(destination, try XCTUnwrap(bitmap.makeImage()), nil)
    }
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath,
    line: UInt = #line) async throws {
    for _ in 0..<1000 {
      if condition() { return }
      window?.contentView?.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTFail("Timed out waiting for condition", file: file, line: line)
  }
}
