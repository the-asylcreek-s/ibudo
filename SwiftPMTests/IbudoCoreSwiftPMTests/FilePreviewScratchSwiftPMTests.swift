import Foundation
import IbudoCore
import Testing

@Suite("FilePreviewScratchSwiftPMTests")
struct FilePreviewScratchSwiftPMTests {
  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("scratch-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func entries(_ root: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: root.path)
  }

  private func stage(
    _ scratch: FilePreviewScratch, root: URL, bytes: String
  ) throws -> FilePreviewScratch.Staged {
    try stage(scratch.issueTicket(), root: root, bytes: bytes)
  }

  private func stage(
    _ ticket: FilePreviewScratch.Ticket, root: URL, bytes: String
  ) throws -> FilePreviewScratch.Staged {
    let staged = try ticket.stage(root: root, pathExtension: "pdf")
    try Data(bytes.utf8).write(to: staged.url)
    return staged
  }

  @Test func twoCommitsKeepOneURLAndReplaceTheBytes() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let scratch = FilePreviewScratch()

    let first = try stage(scratch, root: root, bytes: "old").commit()
    let second = try stage(scratch, root: root, bytes: "new").commit()

    #expect(first === second)
    #expect(first.url.pathExtension == "pdf")
    #expect(try String(contentsOf: first.url, encoding: .utf8) == "new")
    #expect(try entries(root).count == 1)
    #expect(try entries(root.appendingPathComponent(try entries(root)[0])) == ["preview.pdf"])
  }

  @Test func descriptorOpenedBeforeTheSecondCommitStillReadsTheOldBytes() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let scratch = FilePreviewScratch()
    let lease = try stage(scratch, root: root, bytes: "old").commit()
    let reader = try FileHandle(forReadingFrom: lease.url)
    defer { try? reader.close() }

    _ = try stage(scratch, root: root, bytes: "new").commit()

    #expect(try reader.readToEnd() == Data("old".utf8))
    #expect(try String(contentsOf: lease.url, encoding: .utf8) == "new")
  }

  @Test func supersededStageThrowsOnCommitAndLeavesNoFile() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let scratch = FilePreviewScratch()
    let older = scratch.issueTicket()
    let newer = scratch.issueTicket()
    let latest = try stage(newer, root: root, bytes: "latest")
    let stale = try stage(older, root: root, bytes: "stale")

    let lease = try latest.commit()
    #expect(throws: CancellationError.self) { try stale.commit() }

    #expect(try String(contentsOf: lease.url, encoding: .utf8) == "latest")
    let directory = root.appendingPathComponent(try entries(root)[0])
    #expect(try entries(directory) == ["preview.pdf"])
  }

  @Test func olderStageCommitsUntilANewerOneHas() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let scratch = FilePreviewScratch()
    let older = scratch.issueTicket()
    let newer = scratch.issueTicket()

    let first = try stage(older, root: root, bytes: "older").commit()
    #expect(try String(contentsOf: first.url, encoding: .utf8) == "older")
    let lease = try stage(newer, root: root, bytes: "newer").commit()

    #expect(try String(contentsOf: lease.url, encoding: .utf8) == "newer")
    let directory = root.appendingPathComponent(try entries(root)[0])
    #expect(try entries(directory) == ["preview.pdf"])
  }

  @Test func uncommittedStageRemovesItsDirectoryWhenNothingWasCommitted() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let scratch = FilePreviewScratch()

    var staged: FilePreviewScratch.Staged? = try stage(scratch, root: root, bytes: "x")
    #expect(try entries(root).count == 1)
    staged = nil

    #expect(try entries(root).isEmpty)
    #expect(staged == nil)
  }

  @Test func uncommittedStageKeepsTheCommittedFile() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let scratch = FilePreviewScratch()
    let lease = try stage(scratch, root: root, bytes: "kept").commit()

    var abandoned: FilePreviewScratch.Staged? = try stage(scratch, root: root, bytes: "dropped")
    abandoned = nil

    #expect(try String(contentsOf: lease.url, encoding: .utf8) == "kept")
    #expect(abandoned == nil)
  }

  @Test func failedFirstStageLeavesNoDirectory() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let blocker = root.appendingPathComponent("blocked")
    try Data().write(to: blocker)
    let scratch = FilePreviewScratch()

    #expect(throws: (any Error).self) {
      try scratch.issueTicket().stage(root: blocker, pathExtension: "pdf")
    }
    #expect(try entries(root) == ["blocked"])
  }

  @Test func droppingTheLeaseRemovesTheDirectory() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var scratch: FilePreviewScratch? = FilePreviewScratch()
    var lease: FilePreviewResourceLease? = try stage(scratch!, root: root, bytes: "x").commit()
    #expect(try entries(root).count == 1)

    scratch = nil
    #expect(try entries(root).count == 1)
    lease = nil

    #expect(try entries(root).isEmpty)
    #expect(lease == nil && scratch == nil)
  }
}
