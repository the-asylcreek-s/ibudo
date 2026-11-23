import IbudoAppShell
import IbudoCore
import IbudoServices

extension IbudoRuntime {
  func makeActivityDiagnosticsPanelController(
    copy: (@MainActor (String) -> Bool)? = nil,
    observeHistory: (
      @MainActor (Int, String?, @escaping @MainActor ([ActivityHistoryEntry]) -> Void) async throws
        -> Void
    )? = nil
  ) -> ActivityDiagnosticsPanelController {
    let owner = activityDiagnostics
    let service = ServerActivityService(client: localServer.client)
    return ActivityDiagnosticsPanelController(
      read: {
        let snapshot = await owner.read()
        let health: DiagnosticsRead<OwnerActivityRecordingHealth>
        do {
          health = .available(try await service.recordingHealth().value)
        } catch is CancellationError { throw CancellationError() } catch { health = .failed }
        return ActivityDiagnosticsSnapshot(
          capturedAt: snapshot.capturedAt, context: snapshot.context, database: snapshot.database,
          failures: snapshot.failures, writer: snapshot.writer, services: snapshot.services,
          remoteLifecycle: snapshot.remoteLifecycle, restore: snapshot.restore,
          ownerRecording: health)
      },
      copy: copy ?? { [weak self] in self?.browserPasteboardCopyResult($0) ?? false },
      recordOpen: { owner.recordOpen() },
      recordRefresh: { owner.recordRefresh(snapshot: $0, durationMilliseconds: $1) },
      recordCopy: { owner.recordCopy(succeeded: $0, durationMilliseconds: $1) },
      observeEvents: observeHistory ?? { limit, revealID, receive in
        try await service.observeHistory(limit: limit, includingEventID: revealID) { records in
          await receive(records.map(ActivityHistoryEntry.init(record:)))
        }
      },
      recordEvents: {
        owner.recordHistory(action: $0, succeeded: $1, count: $2, durationMilliseconds: $3)
      })
  }
}

@MainActor
func makeForwardedActivityPanel(
  client: ServerServiceClient, copy: @escaping @MainActor (String) -> Bool
) -> ActivityDiagnosticsPanelController {
  let service = ServerActivityService(client: client)
  return ActivityDiagnosticsPanelController(
    copy: copy,
    observeEvents: { limit, revealID, receive in
      try await service.observeHistory(limit: limit, includingEventID: revealID) { records in
        await receive(records.map(ActivityHistoryEntry.init(record:)))
      }
    },
    readOwnerHealth: { try await service.recordingHealth().value })
}
