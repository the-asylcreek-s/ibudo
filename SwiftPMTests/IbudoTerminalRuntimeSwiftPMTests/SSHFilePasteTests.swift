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

  func testDirectoryAcknowledgementRejectsForeignPathsExtraOutputAndWrongTimestamp() throws {
    let directory = "/tmp/ibudo-paste-20261012-120000-0123456789"
    XCTAssertEqual(try SSHFilePasteTransfer.acknowledgedDirectory(Data((directory + "\n").utf8),
      timestamp: "20261012-120000"), directory)
    for output in [directory, directory + "\nnoise", directory + "/file\n", "/tmp/other\n"] {
      XCTAssertThrowsError(try SSHFilePasteTransfer.acknowledgedDirectory(Data(output.utf8),
        timestamp: "20261012-120000"))
    }
  }

  func testBatchStreamsThroughBundledHelperPreservingNamesBytesAndKeepBoth() async throws {
    let root = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("destination")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let names = ["résumé with spaces.pdf", "quote'$().zip", "empty.bin"]
    let contents = [Data(repeating: 42, count: 131_333), Data([0, 255, 10]), Data()]
    let files = try zip(names, contents).map { name, data in
      let url = root.appendingPathComponent(name)
      try data.write(to: url)
      return try SSHLocalUploadFile.capture(url)
    }
    let paths = try await SSHFilePasteTransfer.uploadBatch(files + [files[0]], directory: destination.path,
      upload: { file in
        try await SSHFileUploadTransfer.upload(file, destination: destination.path,
          collisionPolicy: .keepBoth, handle: self.uploadHandle())
      }, validate: {}, cleanup: { XCTFail("Successful batch must remain"); return true })
    XCTAssertEqual(paths.map { ($0 as NSString).lastPathComponent }, names + ["résumé with spaces (1).pdf"])
    for (path, expected) in zip(paths, contents + [contents[0]]) {
      XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), expected)
    }
    for (file, expected) in zip(files, contents) {
      XCTAssertEqual(try Data(contentsOf: file.url), expected)
    }
  }

  func testPartialBatchSourceChangeCleansDirectoryAndNeverInsertsPaths() async throws {
    let root = try fixtureDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("destination")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let files = try ["first.pdf", "second.zip"].map { name in
      let url = root.appendingPathComponent(name)
      try Data([1]).write(to: url)
      return try SSHLocalUploadFile.capture(url)
    }
    try Data([2, 3]).write(to: files[1].url)
    let coordinator = SSHImagePasteCoordinator()
    var events: [SSHImagePasteEvent] = []
    var uploaded = 0
    coordinator.observer = { events.append($0) }
    coordinator.enqueueFiles(origin: .init(paneContentID: "pane", processGeneration: .init(),
      workspaceTabID: nil, windowID: nil), files: files,
      clipboardMetadata: .init(offeredTypes: [], conversion: .originalFiles),
      upload: { _ in
        try await SSHFilePasteTransfer.uploadBatch(files, directory: destination.path,
          upload: { file in
            let result = try await SSHFileUploadTransfer.upload(file, destination: destination.path,
              handle: self.uploadHandle())
            uploaded += 1
            return result
          }, validate: {}, cleanup: {
            do { try FileManager.default.removeItem(at: destination); return true } catch { return false }
          })
      }, cleanup: { _ in XCTFail("No complete batch was acknowledged"); return true },
      isCurrent: { true }, deliver: { _ in XCTFail("Partial batch inserted"); return true })
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while events.last?.phase != .failed && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(uploaded, 1)
    XCTAssertEqual(events.last?.diagnosticCode, "file_paste_sourceChanged")
    XCTAssertEqual(events.last?.remotePaths, [])
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(try Data(contentsOf: files[0].url), Data([1]))
    XCTAssertEqual(try Data(contentsOf: files[1].url), Data([2, 3]))
  }

  private func uploadHandle() async throws -> any SSHRemoteHelperStreamingHandle {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    return try await SSHCapabilityProcessAdapter().startStreamingForTesting(
      executablePath: root.appending(path: "Ibudo/remote-helpers/bin/ibudo-remote/darwin-arm64/ibudo-remote").path,
      arguments: ["internal-upload"], environment: ["PATH": "/usr/bin:/bin"],
      identity: .init(paneContentID: "file-paste-test", generation: .init(), role: .upload))
  }

  private func fixtureDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}
