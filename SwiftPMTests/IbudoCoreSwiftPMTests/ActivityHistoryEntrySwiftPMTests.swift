import Foundation
import IbudoCore
import Testing

struct ActivityHistoryEntrySwiftPMTests {
  @Test func projectionPreservesHumanTextAndCodesWhileRedactingOldRows() {
    let event = ActivityHistoryEntry(record: .init(draft: .init(
      id: "stable", category: .git, eventType: "git.refresh", severity: .error,
      status: .failed, summary: "Automatic Git refresh failed. token=privateToken",
      message: "Retry the refresh. Authorization: Bearer privateBearer",
      diagnosticCode: "git_execution_unavailable", recovery: .retryable,
      context: .init(cwd: "RAW_PATH", hostAlias: "RAW_HOST"),
      metadata: ["payload": .string("RAW_PAYLOAD")])) )
    #expect(event.summary.contains("Automatic Git refresh failed."))
    #expect(event.message!.contains("Retry the refresh."))
    #expect(event.diagnosticCode == "git_execution_unavailable")
    #expect(!event.summary.contains("privateToken"))
    #expect(!event.message!.contains("privateBearer"))
    #expect(!String(reflecting: event).contains("RAW_PAYLOAD"))
    #expect(event.context.summary == "RAW_HOST · RAW_PATH")
    #expect(event.id == "stable")
  }

  @Test func projectionBoundsTextAndRetainsFileCodesAndRecovery() {
    let event = ActivityHistoryEntry(record: .init(draft: .init(category: .fileTree,
      eventType: "file.search", severity: .warning, status: .recovered,
      summary: String(repeating: "x", count: 500), message: String(repeating: "y", count: 4000),
      diagnosticCode: "file_search_rebuild_failed", recovery: .autoRecovered)))
    #expect(event.summary.count <= 200)
    #expect(event.message!.count <= 2000)
    #expect(event.diagnosticCode == "file_search_rebuild_failed")
    #expect(event.status == .recovered)
    #expect(event.recovery == .autoRecovered)
  }

  @Test func onlyValidatedUploadMetadataBecomesAnExactCopyTarget() {
    let path = "/tmp/ibudo-paste-20261009-120000-AbCd012345/image.png"
    func entry(_ value: String) -> ActivityHistoryEntry {
      ActivityHistoryEntry(record: .init(draft: .init(category: .ssh,
        eventType: "ssh.image_paste.failed", severity: .error, status: .failed,
        summary: "Image paste failed", message: "Truncated or redacted display text",
        metadata: ["image_paste_remote_path": .string(value)])))
    }
    #expect(entry(path).retainedRemotePath == path)
    for invalid in [path + "\n", path + "; command", "/tmp/image.png", "token=private", String(repeating: "x", count: 300)] {
      #expect(entry(invalid).retainedRemotePath == nil)
    }
  }

  @Test func retainedCopyPathsPreserveLegacyRowsAndDestinationKind() {
    let path = "/destination/notes with spaces.txt"
    for isLocal: Bool? in [nil, true, false] {
      var metadata = UploadedFileRetainedPath.metadata(path: path, destinationIsLocal: isLocal)
      metadata["upload_outcome"] = .string("uploaded")
      func entry() -> ActivityHistoryEntry {
        ActivityHistoryEntry(record: .init(draft: .init(category: .ssh,
          eventType: "ssh.file_upload", severity: .info, status: .succeeded,
          summary: "File copied", metadata: metadata)))
      }
      #expect(entry().retainedRemotePath == path)
      #expect(entry().retainedPathIsLocal == (isLocal == true))
      let key = isLocal == nil ? "upload_remote_path" : "upload_path"
      metadata[key] = .string("/destination/changed.txt")
      #expect(entry().retainedRemotePath == nil)
      metadata[key] = .string(path)
      metadata["upload_outcome"] = .string("unconfirmed")
      #expect(entry().retainedRemotePath == nil)
    }
  }

  @Test func localDestinationNeverUsesLegacyRemotePath() {
    var metadata = UploadedFileRetainedPath.metadata(path: "/remote/notes.txt")
    metadata["upload_outcome"] = .string("uploaded")
    metadata["upload_destination_kind"] = .string("local")
    let draft = ActivityEventDraft(category: .ssh, eventType: "ssh.file_upload", severity: .info,
      status: .succeeded, summary: "File copied", metadata: metadata)
    #expect(UploadedFileRetainedPath.path(in: draft) == nil)
  }

  @Test func filePasteRecoveryRequiresExactBatchDigestAndOwnedDirectory() {
    let directory = "/tmp/ibudo-paste-20261012-120000-0123456789"
    let paths = [directory + "/a space.pdf", directory + "/quote'$().zip"]
    var metadata = FilePasteRetainedPaths.metadata(paths)
    metadata["paste_content_kind"] = .string("files")
    func draft(type: String = "ssh.image_paste", status: ActivityEventStatus = .failed) -> ActivityEventDraft {
      .init(category: .ssh, eventType: type, severity: .error, status: status,
        summary: "Files uploaded; paths could not be pasted", metadata: metadata)
    }
    #expect(FilePasteRetainedPaths.copyText(in: draft()) ==
      "'" + paths[0] + "' '" + directory + "/quote'\"'\"'$().zip'")
    #expect(FilePasteRetainedPaths.copyText(in: draft(type: "unrelated")) == nil)
    #expect(FilePasteRetainedPaths.copyText(in: draft(status: .succeeded)) == nil)
    metadata["file_paste_paths"] = .string("[\"" + directory + "/changed.pdf\"]")
    #expect(FilePasteRetainedPaths.copyText(in: draft()) == nil)
    for invalid in [["/tmp/not-owned/file.pdf"], [directory + "/../file"],
                    [paths[0], "/tmp/another/file"], [directory + "/line\nbreak"], [String]()] {
      #expect(FilePasteRetainedPaths.metadata(invalid).isEmpty)
    }
  }

}
