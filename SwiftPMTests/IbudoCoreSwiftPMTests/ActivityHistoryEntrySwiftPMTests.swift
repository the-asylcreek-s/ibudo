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
    #expect(!String(reflecting: event).contains("RAW_"))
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
}
