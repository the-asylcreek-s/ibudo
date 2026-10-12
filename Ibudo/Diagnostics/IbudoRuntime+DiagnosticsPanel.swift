import IbudoAppShell
import IbudoCore

extension IbudoRuntime {
  func makeActivityDiagnosticsPanelController(
    copy: (@MainActor (String) -> Bool)? = nil
  ) -> ActivityDiagnosticsPanelController {
    let owner = activityDiagnostics
    return ActivityDiagnosticsPanelController(
      read: { await owner.read() },
      copy: copy ?? { [weak self] in self?.browserPasteboardCopyResult($0) ?? false },
      recordOpen: { owner.recordOpen() },
      recordRefresh: { owner.recordRefresh(snapshot: $0, durationMilliseconds: $1) },
      recordCopy: { owner.recordCopy(succeeded: $0, durationMilliseconds: $1) },
      observeEvents: { [activityEventStore] limit, revealID, receive in
        for try await records in activityEventStore.observeHistory(limit: limit, includingEventID: revealID) {
          try Task.checkCancellation()
          receive(records.map(ActivityHistoryEntry.init(record:)))
        }
      },
      recordEvents: { owner.recordHistory(action: $0, succeeded: $1, count: $2, durationMilliseconds: $3) })
  }
}
