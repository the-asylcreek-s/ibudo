import Foundation
import IbudoCommands
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class FilePreviewDownloadServiceTests: XCTestCase {
  private var folder: URL!
  private var outcomes: [FileDownloadOutcome] = []

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("download-service-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func service(directory: String?, panel: URL? = nil) -> FilePreviewDownloadService {
    FilePreviewDownloadService(
      config: { IbudoConfig.Downloads(directory: directory) },
      savePanel: { _ in panel },
      activity: nil,
      notify: { [unowned self] in outcomes.append($0) })
  }

  private func reader(_ bytes: String = "full contents") -> FilePreviewDownloadService.ReaderFactory {
    let data = Data(bytes.utf8)
    return {
      SSHFileCopyReader(
        basename: "report.txt", size: Int64(data.count), validate: {},
        readChunk: { offset, count in data.subdata(in: Int(offset)..<Int(offset) + count) })
    }
  }

  private func run(_ service: FilePreviewDownloadService, _ reader: @escaping FilePreviewDownloadService.ReaderFactory) async {
    await service.download(
      path: "/srv/report.txt", source: "host", context: ActivityEventContext(), reader: reader
    ).value
  }

  func testDownloadIsHiddenOnlyWhenThePreviewHasNoFileToFetch() throws {
    let remote = try RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
      rootPath: "/srv", path: "/srv/report.txt")
    let location = FilePreviewLocation.remote(remote)
    let identity = FilePreviewRequestIdentity(
      workspaceID: "workspace", tabID: "tab", paneID: "pane", location: location, generation: .initial)
    func availability(_ state: FilePreviewLoadState, forwarded: Bool = false) -> ActionAvailability {
      FilePreviewDownloadService.availability(of: location, forwarded: forwarded, state: state)
    }

    for resolution: FilePreviewResolution in [
      .missing, .unreadable, .directory, .remoteUnavailable, .remoteError,
    ] {
      XCTAssertNotEqual(availability(.failed(resolution, identity)), .available, "\(resolution)")
      XCTAssertNotEqual(availability(.failed(resolution, identity), forwarded: true), .available)
    }
    // A file the preview cannot show is exactly what Download is for.
    for resolution: FilePreviewResolution in [
      .binary, .unsupported, .oversized(byteCount: 10, limit: 5), .quickLookCandidate,
    ] {
      XCTAssertEqual(availability(.failed(resolution, identity)), .available, "\(resolution)")
    }
    XCTAssertEqual(availability(.idle), .available)
    XCTAssertEqual(availability(.loading(identity)), .available)
    XCTAssertEqual(availability(.ready(.quickLookCandidate, identity)), .available)
  }

  func testConfiguredFolderKeepsBothWithoutAskingAndReportsTheSavedPath() async throws {
    try Data("old".utf8).write(to: folder.appendingPathComponent("report.txt"))
    let configured = service(directory: folder.path, panel: nil)

    await run(configured, reader())

    let saved = folder.appendingPathComponent("report (1).txt")
    XCTAssertEqual(outcomes, [.saved(path: FileTreeRuntimeStore.canonicalFolderPath(saved.path))])
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "full contents")
    XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("report.txt"), encoding: .utf8), "old")
  }

  func testConfiguredPrivateTmpFolderSavesInsteadOfFailingOnItsSymlinkSpelling() async throws {
    // `resolvingSymlinksInPath` turns /private/tmp into the /tmp symlink, which O_NOFOLLOW refuses.
    let name = "ibd406-\(UUID().uuidString).txt"
    let data = Data("full contents".utf8)
    let saved = URL(fileURLWithPath: "/private/tmp/\(name)")
    defer { try? FileManager.default.removeItem(at: saved) }

    await run(service(directory: "/private/tmp")) {
      SSHFileCopyReader(
        basename: name, size: Int64(data.count), validate: {},
        readChunk: { offset, count in data.subdata(in: Int(offset)..<Int(offset) + count) })
    }

    XCTAssertEqual(outcomes, [.saved(path: saved.path)])
    XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "full contents")
  }

  func testSavePanelNameWinsAndReplacesWhenNoFolderIsConfigured() async throws {
    let chosen = folder.appendingPathComponent("renamed.txt")
    try Data("old".utf8).write(to: chosen)

    await run(service(directory: nil, panel: chosen), reader())

    XCTAssertEqual(outcomes, [.saved(path: chosen.resolvingSymlinksInPath().path)])
    XCTAssertEqual(try String(contentsOf: chosen, encoding: .utf8), "full contents")
  }

  func testCancellingTheSavePanelEndsSilently() async {
    var readerCalled = false
    await run(service(directory: nil, panel: nil)) {
      readerCalled = true
      return try await self.reader()()
    }
    XCTAssertTrue(outcomes.isEmpty)
    XCTAssertFalse(readerCalled)
  }

  func testMissingConfiguredFolderFailsWithoutFallingBackToThePanel() async {
    let missing = folder.appendingPathComponent("nope").path

    await run(service(directory: missing, panel: folder.appendingPathComponent("x.txt")), reader())

    guard case .failed(let name, let message) = outcomes.first else {
      return XCTFail("Expected a failure, got \(outcomes)")
    }
    XCTAssertEqual(name, "report.txt")
    XCTAssertTrue(message.contains(missing))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
  }

  func testReadOnlyFolderSaysSoInsteadOfBlamingDiskSpace() async throws {
    // Like the root of a Google Drive folder: listable, but new files are refused.
    let readOnly = folder.appendingPathComponent("drive-root", isDirectory: true)
    try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }

    await run(service(directory: nil, panel: readOnly.appendingPathComponent("x.txt")), reader())

    guard case .failed(_, let message) = outcomes.first else {
      return XCTFail("Expected a failure, got \(outcomes)")
    }
    XCTAssertTrue(message.contains("doesn't accept new files"), message)
  }

  func testRelativeConfiguredFolderIsRejectedInsteadOfUsingTheWorkingDirectory() async {
    for relative in ["Downloads", "./out"] {
      outcomes = []
      var readerCalled = false
      await run(service(directory: relative)) {
        readerCalled = true
        return try await self.reader()()
      }
      guard case .failed(_, let message) = outcomes.first else {
        return XCTFail("Expected a failure for \(relative), got \(outcomes)")
      }
      XCTAssertTrue(message.contains("full path"))
      XCTAssertTrue(message.contains(relative))
      XCTAssertFalse(readerCalled)
    }
  }

  func testReaderFailureReachesTheUser() async {
    await run(service(directory: folder.path)) { throw SSHFileUploadError.staleSession }

    XCTAssertEqual(
      outcomes,
      [.failed(name: "report.txt", message: FilePreviewDownloadService.message(for: SSHFileUploadError.staleSession))])
    XCTAssertTrue(outcomes.first.map { "\($0)".contains("Reconnect") } == true)
  }

  func testDownloadIsAvailableForRemoteFilesAndForwardedOwnerFilesOnly() throws {
    let local = FilePreviewLocation.local(try LocalFileLocation(path: "/tmp/a.txt"))
    let remote = FilePreviewLocation.remote(
      try RemoteFileLocation(
        sourcePaneContentID: PaneContentID("pane"),
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "host"), rootPath: "/", path: "/srv/a.txt"))

    XCTAssertFalse(FilePreviewDownloadService.isAvailable(local, forwarded: false))
    XCTAssertTrue(FilePreviewDownloadService.isAvailable(local, forwarded: true))
    XCTAssertTrue(FilePreviewDownloadService.isAvailable(remote, forwarded: false))
    XCTAssertTrue(FilePreviewDownloadService.isAvailable(remote, forwarded: true))
  }
}
