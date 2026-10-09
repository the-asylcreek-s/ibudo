import Foundation
import GRDB
import IbudoCore
import Testing
@testable import IbudoStorage

struct ActivityHistorySwiftPMTests {
  @Test func historyIncludesEveryStatusAndPagesInStableOrder() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    defer { try? database.close() }
    let store = ActivityEventStore(database: database)
    let time = Date().addingTimeInterval(-60)
    let drafts = ActivityEventStatus.allCases.enumerated().map { index, status in
      ActivityEventDraft(id: "\(index)", occurredAt: time, category: .system,
        eventType: "test", severity: .info, status: status, summary: "Outcome \(index)")
    }
    _ = try store.append(drafts)
    var page = store.observeHistory(limit: 3).makeAsyncIterator()
    let first = try await page.next()!
    #expect(first.map(\.draft.id) == ["4", "3", "2"])
    var expanded = store.observeHistory(limit: 6).makeAsyncIterator()
    let all = try await expanded.next()!
    #expect(all.map(\.draft.status) == ActivityEventStatus.allCases.reversed())
    #expect(all.prefix(3) == first[...])
    _ = try store.append(.init(id: "new", category: .system, eventType: "test",
      severity: .info, status: .succeeded, summary: "New event"))
    let updated = try await page.next()!
    let expandedUpdate = try await expanded.next()!
    #expect(updated.map(\.draft.id) == ["new", "4", "3"])
    #expect(expandedUpdate.map(\.draft.id) == ["new", "4", "3", "2", "1", "0"])
  }

  @Test func observationDeliversEmptyInsertUpdateAndStopsOnCancellation() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    defer { try? database.close() }
    let store = ActivityEventStore(database: database)
    var iterator = store.observeHistory(limit: 100).makeAsyncIterator()
    #expect(try await iterator.next() == [])
    _ = try store.append(.init(id: "event", category: .git, eventType: "git.refresh",
      severity: .info, status: .started, summary: "Refreshing changes"))
    #expect(try await iterator.next()?.first?.draft.status == .started)
    try await database.queue.write { db in
      try db.execute(sql: "UPDATE activity_events SET status = 'succeeded', summary = 'Changes refreshed' WHERE id = 'event'")
    }
    #expect(try await iterator.next()?.first?.draft.summary == "Changes refreshed")
    let probe = ObservationProbe()
    let task = Task {
      var observation = store.observeHistory(limit: 100).makeAsyncIterator()
      _ = try await observation.next()
      await probe.markRead()
      try Task.checkCancellation()
      return try await observation.next()
    }
    while !(await probe.didRead) { await Task.yield() }
    task.cancel()
    do {
      let result = try await task.value
      #expect(result == nil)
    } catch { #expect(error is CancellationError) }
    _ = try store.append(.init(category: .system, eventType: "after.cancel", severity: .info,
      status: .succeeded, summary: "After cancellation"))
    #expect(try store.count() == 2)
  }

  @Test func closedDatabaseFailsRatherThanReturningEmptyHistory() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    try database.close()
    var iterator = store.observeHistory(limit: 100).makeAsyncIterator()
    await #expect(throws: (any Error).self) { _ = try await iterator.next() }
  }
}

private actor ObservationProbe {
  private(set) var didRead = false
  func markRead() { didRead = true }
}
