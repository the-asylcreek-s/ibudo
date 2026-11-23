import Foundation
import IbudoCore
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
  private var resetting = false
  private var finishing = false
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
    guard !failed, !resetting, !finishing else { return false }
    pending = Write(snapshot: snapshot, complete: complete)
    if worker == nil {
      worker = Task { await drain() }
    }
    return true
  }

  func fail() {
    failed = true
  }

  func finishSaving(timeout: Duration = .seconds(2)) async throws {
    finishing = true
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while worker != nil || resetting {
      guard ContinuousClock.now < deadline, !Task.isCancelled else {
        fail()
        throw ServerServiceError.timeout
      }
      try? await Task.sleep(for: .milliseconds(25))
    }
  }

  func reset() async throws {
    guard !resetting, !finishing else {
      throw ServerServiceError.remote(code: "busy", message: "The layout is busy.")
    }
    resetting = true
    defer { resetting = false }

    // Only a mutation already in flight may finish ahead of this explicit reset.
    pending = nil
    await worker?.value
    pending = nil
    do {
      try await resetCurrentRows()
    } catch ServerServiceError.remote("session_conflict", _) {
      try await resetCurrentRows()
    }
  }

  private func resetCurrentRows() async throws {
    let loaded = try await service.read().value
    let keys = try SessionResetTerminalIntent.keys(for: loaded.snapshot.storageRows.paneTabs)
    let reply = try await service.reset(
      expectedRevision: loaded.sessionRevision, resetTerminals: keys)
    accept(reply)
  }

  private func drain() async {
    defer { worker = nil }
    while !failed, let write = pending {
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
