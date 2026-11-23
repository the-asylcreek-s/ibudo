import Foundation
import IbudoServices
import IbudoStorage
import Observation

/// Serializes layout replacements and keeps the newest eligible capture while a save is in flight.
@MainActor
@Observable
final class ServerSessionPersistence {
  private struct Write {
    let snapshot: SessionRowSnapshot
    let complete: @MainActor (Result<Void, Error>) -> Void
  }

  private let service: ServerSessionService
  private let database: AppDatabase
  private var revision: String
  private var pending: Write?
  private var worker: Task<Void, Never>?
  private(set) var failed = false

  init(service: ServerSessionService, revision: String, database: AppDatabase) {
    self.service = service
    self.revision = revision
    self.database = database
  }

  @discardableResult
  func enqueue(
    _ snapshot: SessionRowSnapshot, complete: @escaping @MainActor (Result<Void, Error>) -> Void
  ) -> Bool {
    guard !failed else { return false }
    pending = Write(snapshot: snapshot, complete: complete)
    if worker == nil {
      worker = Task { await drain() }
    }
    return true
  }

  private func drain() async {
    defer { worker = nil }
    while let write = pending {
      pending = nil
      do {
        let reply = try await service.replace(
          ServerSessionSnapshot(rows: write.snapshot), expectedRevision: revision)
        accept(reply)
        write.complete(.success(()))
      } catch {
        failed = true
        pending = pending ?? write
        write.complete(.failure(error))
        return
      }
    }
  }

  private func accept(_ reply: ServerSessionService.MutationResult) {
    revision = reply.sessionRevision
    for tab in reply.removedTabs {
      database.requestFileSearchCleanup(workspaceID: tab.workspaceID, tabID: tab.tabID)
    }
  }
}
