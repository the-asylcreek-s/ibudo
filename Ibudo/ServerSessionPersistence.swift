import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation

/// Serializes layout replacements and keeps the newest eligible capture while a save is in flight.
@MainActor
@Observable
final class ServerSessionPersistence {
  private struct Write {
    let snapshot: SessionRowSnapshot
    let completions: [@MainActor (Result<Void, Error>) -> Void]

    @MainActor func complete(_ result: Result<Void, Error>) {
      for completion in completions { completion(result) }
    }
  }

  let localServer: LocalServerService
  private let service: ServerSessionService
  private let database: AppDatabase
  private let viewState: SessionViewStateStore?
  private var revision: String
  private var sharedBaseline: SessionRowSnapshot?
  private var pending: Write?
  private var worker: Task<Void, Never>?
  private var resetting = false
  private var finishing = false
  private(set) var failed = false

  init(
    localServer: LocalServerService, service: ServerSessionService, revision: String,
    database: AppDatabase, viewState: SessionViewStateStore? = nil
  ) {
    self.localServer = localServer
    self.service = service
    self.revision = revision
    self.database = database
    self.viewState = viewState
  }

  var usesLocalViewState: Bool { viewState?.hasDurableImport == true }

  func seedSharedBaseline(_ snapshot: SessionRowSnapshot) {
    sharedBaseline = try? SessionViewStateRows.sharedContent(snapshot)
  }

  func matchesSharedBaseline(_ snapshot: SessionRowSnapshot) -> Bool {
    guard let sharedBaseline else { return false }
    return (try? SessionViewStateRows.sharedContent(snapshot)) == sharedBaseline
  }

  @discardableResult
  func enqueue(
    _ snapshot: SessionRowSnapshot, complete: @escaping @MainActor (Result<Void, Error>) -> Void
  ) -> Bool {
    guard !failed, !resetting, !finishing else {
      complete(.failure(CancellationError()))
      return false
    }
    viewState?.capture(snapshot)
    // The newer capture covers every caller waiting on the superseded pending capture.
    pending = Write(snapshot: snapshot, completions: (pending?.completions ?? []) + [complete])
    if worker == nil {
      worker = Task { await drain() }
    }
    return true
  }

  func fail(_ error: Error) {
    failed = true
    discardPending(error)
  }

  private func discardPending(_ error: Error) {
    let write = pending
    pending = nil
    write?.complete(.failure(error))
  }

  func finishSaving(timeout: Duration = .seconds(2)) async throws {
    finishing = true
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while worker != nil || resetting {
      guard ContinuousClock.now < deadline, !Task.isCancelled else {
        fail(ServerServiceError.timeout)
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
    discardPending(CancellationError())
    await worker?.value
    do {
      try await resetCurrentRows()
    } catch ServerServiceError.remote("session_conflict", _) {
      try await resetCurrentRows()
    }
    sharedBaseline = nil
    viewState?.clearAfterReset()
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
        // If the rows cannot be stripped they are sent as captured: a view-state problem must
        // not stop layout saves.
        let stripped =
          usesLocalViewState ? (try? SessionViewStateRows.stripped(write.snapshot)) : nil
        let comparison =
          stripped == nil ? nil : (try? SessionViewStateRows.sharedContent(write.snapshot))
        if let comparison, comparison == sharedBaseline {
          write.complete(.success(()))
          continue
        }
        let rows = stripped ?? write.snapshot
        let reply = try await service.replace(
          ServerSessionSnapshot(rows: rows), expectedRevision: revision)
        accept(reply)
        sharedBaseline = comparison
        write.complete(.success(()))
      } catch {
        fail(error)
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
