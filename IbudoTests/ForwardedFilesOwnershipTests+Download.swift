import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension ForwardedFilesOwnershipTests {
  func testForwardedDownloadReadsThroughOwnerAndReportsItsFailure() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")],
      files: ["/repo/notes.txt": "owner contents"])
    let (local, remote) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("forwarded-download-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var outcomes: [FileDownloadOutcome] = []
    let service = FilePreviewDownloadService(
      config: { IbudoConfig.Downloads(directory: folder.path) }, activity: nil,
      notify: { outcomes.append($0) })
    let opened = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/notes.txt")]),
      context: remote.actionContext())
    guard case .succeeded = opened else { return XCTFail("Preview refused: \(opened)") }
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
    else { return XCTFail("Download refused") }

    // The fixture's revision is not the server's 64-hex token, so the copy source refuses the read.
    // What matters here: the read went to the owner, and the refusal reached the user.
    try await waitForFiles { !outcomes.isEmpty }
    let reachedOwner = try await owner.waitForRequests(["files.read"])
    XCTAssertTrue(reachedOwner)
    guard case .failed(let name, _) = outcomes.first else {
      return XCTFail("Expected a reported failure, got \(outcomes)")
    }
    XCTAssertEqual(name, "notes.txt")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
  }
}
