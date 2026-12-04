import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension ForwardedFilesOwnershipTests {
  func testForwardedDownloadSavesOwnerFileOnTheViewersMac() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("preview")],
      files: ["/repo/notes.txt": "owner contents"])
    await owner.serveCopyReads(of: "/repo/notes.txt")
    let run = try await downloadFromForwardedPreview(owner: owner)

    guard case .saved(let path) = run.outcomes.first else {
      return XCTFail("Expected a saved file, got \(run.outcomes)")
    }
    XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "owner contents")
    XCTAssertEqual(
      URL(fileURLWithPath: path).deletingLastPathComponent().resolvingSymlinksInPath(),
      run.folder.resolvingSymlinksInPath())
  }

  func testForwardedDownloadReadsThroughOwnerAndReportsItsFailure() async throws {
    // This fixture file keeps the preview-only revision, which the copy source refuses.
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("preview")],
      files: ["/repo/notes.txt": "owner contents"])
    let run = try await downloadFromForwardedPreview(owner: owner)

    let reachedOwner = try await owner.waitForRequests(["files.read"])
    XCTAssertTrue(reachedOwner)
    guard case .failed(let name, _) = run.outcomes.first else {
      return XCTFail("Expected a reported failure, got \(run.outcomes)")
    }
    XCTAssertEqual(name, "notes.txt")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: run.folder.path), [])
  }

  /// Opens `/repo/notes.txt` in a forwarded workspace, downloads it into a temporary
  /// `downloads.directory`, and returns the first reported outcome.
  private func downloadFromForwardedPreview(
    owner: FilesOwnerFixture
  ) async throws -> (outcomes: [FileDownloadOutcome], folder: URL) {
    let (local, remote) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("forwarded-download-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    let sink = OutcomeSink()
    let service = FilePreviewDownloadService(
      config: { IbudoConfig.Downloads(directory: folder.path) }, activity: nil,
      notify: { sink.outcomes.append($0) })
    let opened = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/notes.txt")]),
      context: remote.actionContext())
    guard case .succeeded = opened else { throw Refused(detail: "Preview refused: \(opened)") }
    let pane = try XCTUnwrap(
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    try await waitForFiles { remote.files.previews.model(for: pane.id) != nil }
    let download = ActionRequest(
      id: "file_preview.download", payload: ["pane_id": .string(pane.id.rawValue)])

    XCTAssertNotEqual(
      local.actionDispatcher.availability(download, context: remote.actionContext()), .available,
      "No viewer download service, no download")
    remote.files.downloads = { service }
    XCTAssertEqual(
      local.actionDispatcher.availability(download, context: remote.actionContext()), .available)
    guard case .succeeded = local.actionDispatcher.dispatch(download, context: remote.actionContext())
    else { throw Refused(detail: "Download refused") }
    try await waitForFiles { !sink.outcomes.isEmpty }
    return (sink.outcomes, folder)
  }
}

@MainActor
private final class OutcomeSink {
  var outcomes: [FileDownloadOutcome] = []
}

private struct Refused: Error { let detail: String }
