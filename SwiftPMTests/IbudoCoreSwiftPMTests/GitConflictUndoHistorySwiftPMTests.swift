import Foundation
import Testing
@testable import IbudoCore

struct GitConflictUndoHistorySwiftPMTests {
  @Test func undoUsesAcknowledgedSnapshotsInReverseOrder() throws {
    let original = capture("original", identity: "1")
    let first = capture("first", identity: "2")
    let second = capture("second", identity: "3")
    var history = GitConflictUndoHistory()
    history.record(before: original, after: first)
    history.record(before: first, after: second)
    #expect(try history.dataToRestore(for: second) == first.data)
    let restoredFirst = capture("first", identity: "4")
    history.didRestore(restoredFirst)
    #expect(try history.dataToRestore(for: restoredFirst) == original.data)
    history.didRestore(capture("original", identity: "5"))
    #expect(history.isEmpty)
  }

  @Test func sameBytesWithExternalIdentityChangeClearUndo() {
    let original = capture("original", identity: "1")
    let updated = capture("updated", identity: "2")
    var history = GitConflictUndoHistory()
    history.record(before: original, after: updated)
    let unchanged = history.reconcile(updated)
    #expect(!unchanged)
    let changed = history.reconcile(capture("updated", identity: "external"))
    #expect(changed)
    #expect(history.isEmpty)
  }

  @Test func changedIndexOrOperationRefusesUndo() throws {
    let original = capture("original", identity: "1")
    let updated = capture("updated", identity: "2")
    var history = GitConflictUndoHistory()
    history.record(before: original, after: updated)
    let staged = GitConflictFileCapture(data: updated.data, fileIdentity: updated.fileIdentity,
      indexState: Data("staged".utf8), operationIdentity: updated.operationIdentity, markerWidth: 7)
    #expect(throws: GitConflictServiceError.staleSnapshot) { try history.dataToRestore(for: staged) }
    let changed = history.reconcile(staged)
    #expect(changed)
    #expect(history.isEmpty)
  }

  private func capture(_ content: String, identity: String) -> GitConflictFileCapture {
    GitConflictFileCapture(data: Data(content.utf8), fileIdentity: Data(identity.utf8),
      indexState: Data("unmerged".utf8), operationIdentity: Data("merge".utf8), markerWidth: 7)
  }
}
