import AppKit
import IbudoCore
@testable import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHFilePasteTests: XCTestCase {
  func testNativeFileItemsKeepOrderAndOriginalsAheadOfPNGThumbnail() throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let names = ["résumé with spaces.pdf", "quote'$().zip", "empty.bin", "original.jpeg"]
    let urls = try names.enumerated().map { index, name in
      let url = directory.appendingPathComponent(name)
      try Data(repeating: UInt8(index), count: index).write(to: url)
      return url
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let items = urls.map { url in
      let item = NSPasteboardItem()
      item.setString(url.absoluteString, forType: .fileURL)
      item.setData(Data([1, 2]), forType: .png)
      return item
    }
    XCTAssertTrue(board.writeObjects(items))
    let change = board.changeCount
    guard case .files(let files, let metadata) = SSHImagePasteClipboard.capture(board) else {
      return XCTFail("File URLs must take precedence over thumbnail data")
    }
    XCTAssertEqual(files.map(\.url), urls)
    XCTAssertEqual(files.map(\.size), [0, 1, 2, 3])
    XCTAssertEqual(metadata.conversion, .originalFiles)
    XCTAssertEqual(board.changeCount, change)
    board.clearContents()
    for (index, file) in files.enumerated() {
      XCTAssertEqual(try Data(contentsOf: file.url), Data(repeating: UInt8(index), count: index))
    }
  }

  func testFilesOnlyRejectDirectoryPackageSymlinkMissingAndControlCharacterName() throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let regular = directory.appendingPathComponent("source.pdf")
    try Data([1]).write(to: regular)
    let symlink = directory.appendingPathComponent("link.pdf")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: regular)
    let package = directory.appendingPathComponent("Example.app")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
    let control = directory.appendingPathComponent("line\nbreak")
    try Data().write(to: control)
    for url in [directory, package, symlink, directory.appendingPathComponent("missing"), control] {
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      XCTAssertTrue(board.writeObjects([regular as NSURL, url as NSURL]))
      guard case .invalidFiles(_, _) = SSHImagePasteClipboard.capture(board) else {
        return XCTFail("Invalid member must reject the entire batch")
      }
    }
  }

  func testTooManyFilesAndAFullQueueRejectFiles() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let file = URL(filePath: #filePath)
    let items = (0..<33).map { _ in
      let item = NSPasteboardItem()
      item.setString(file.absoluteString, forType: .fileURL)
      return item
    }
    XCTAssertTrue(board.writeObjects(items))
    guard case .invalidFiles(_, let tooMany) = SSHImagePasteClipboard.capture(board) else {
      return XCTFail("33 files must be rejected")
    }
    XCTAssertEqual(tooMany, "file_paste_tooManyFiles")
    board.clearContents()
    XCTAssertTrue(board.writeObjects([file as NSURL]))
    guard case .invalidFiles(_, let full) = SSHImagePasteClipboard.capture(board, canCapture: false)
    else { return XCTFail("A full queue must reject files") }
    XCTAssertEqual(full, "file_paste_queueFull")
  }

  func testPlaintextAndWebURLsAreNotFilePastes() {
    for value in ["file:///tmp/a.pdf", "/tmp/a.pdf", "https://example.com/a.pdf"] {
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      board.setString(value, forType: .string)
      XCTAssertEqual(SSHImagePasteClipboard.capture(board), .none)
    }
  }

  func testBatchFIFOQuotesAllPathsAndRetainsCompletedBatchOnDeliveryFailure() async throws {
    let directory = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("empty.pdf")
    try Data().write(to: file)
    let files = [try SSHLocalUploadFile.capture(file)]
    let coordinator = SSHImagePasteCoordinator()
    let origin = SSHImagePasteOrigin(paneContentID: "pane", processGeneration: .init(),
      workspaceTabID: "original-tab", windowID: nil)
    var events: [SSHImagePasteEvent] = []
    var delivered: [String] = []
    var order: [Int] = []
    coordinator.observer = { events.append($0) }
    let paths = ["/tmp/a space.pdf", "/tmp/a'$().zip"]
    for index in 0..<2 {
      coordinator.enqueueFiles(origin: origin, files: files,
        clipboardMetadata: .init(offeredTypes: ["public.file-url"], conversion: .originalFiles),
        upload: { _ in order.append(index); return paths },
        cleanup: { _ in XCTFail("Delivery failure must retain uploaded files"); return true },
        isCurrent: { true }, deliver: { delivered.append($0); return index == 0 })
    }
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(order, [0, 1])
    XCTAssertEqual(delivered, Array(repeating: "'/tmp/a space.pdf' '/tmp/a'\"'\"'$().zip'", count: 2))
    XCTAssertEqual(events.last?.phase, .failed)
    XCTAssertEqual(events.last?.remotePaths, paths)
    XCTAssertTrue(events.allSatisfy { $0.fileCount == 1 && $0.isFilePaste && $0.origin == origin })
  }

  func testStaleOrCancelledCompletedBatchCleansUpWithoutInsertion() async throws {
    for cancel in [false, true] {
      let coordinator = SSHImagePasteCoordinator()
      var current = true
      var cleaned: [String] = []
      var events: [SSHImagePasteEvent] = []
      coordinator.observer = { event in
        events.append(event)
        if event.phase == .acknowledged {
          if cancel { coordinator.cancel("pane") } else { current = false }
        }
      }
      coordinator.enqueueFiles(origin: .init(paneContentID: "pane", processGeneration: .init(),
        workspaceTabID: nil, windowID: nil), files: [],
        clipboardMetadata: .init(offeredTypes: [], conversion: .originalFiles),
        upload: { _ in ["/tmp/file.pdf"] }, cleanup: { cleaned = $0; return true },
        isCurrent: { current }, deliver: { _ in XCTFail("Stale batch delivered"); return true })
      for _ in 0..<100 { await Task.yield() }
      XCTAssertEqual(cleaned, ["/tmp/file.pdf"])
      XCTAssertEqual(events.last?.phase, .cancelled)
      XCTAssertEqual(events.last?.remotePaths, [])
    }
  }

  func testPartialBatchFailureCleansDirectoryAndReportsTheCause() async throws {
    let root = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try ["first.pdf", "second.zip"].map { name in
      let url = root.appendingPathComponent(name)
      try Data([1]).write(to: url)
      return try SSHLocalUploadFile.capture(url)
    }
    var uploaded = 0
    var cleaned = false
    do {
      _ = try await SSHFilePasteTransfer.uploadBatch(files, directory: "/tmp/batch",
        upload: { file in
          uploaded += 1
          guard uploaded == 1 else { throw SSHFileUploadError.sourceChanged }
          return .init(outcome: .uploaded, basename: file.url.lastPathComponent,
            path: "/tmp/batch/" + file.url.lastPathComponent, bytes: file.size)
        }, validate: {}, cleanup: { cleaned = true; return true })
      XCTFail("A failed member must fail the batch")
    } catch let failure as SSHFilePasteFailure {
      XCTAssertEqual(SSHImagePasteTransfer.diagnosticCode(failure), "file_paste_sourceChanged")
      XCTAssertFalse(failure.cleanupFailed)
    }
    XCTAssertEqual(uploaded, 2)
    XCTAssertTrue(cleaned)
  }

  private func fixtureDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}
