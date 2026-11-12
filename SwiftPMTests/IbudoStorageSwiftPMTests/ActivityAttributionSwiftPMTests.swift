import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("Activity producer attribution")
struct ActivityAttributionSwiftPMTests {
  @Test
  func nativeAppendOverridesSuppliedServerAttribution() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let event = try store.append(
      ActivityEventDraft(
        id: "native", category: .git, eventType: "git.started", severity: .info,
        status: .started, summary: "Started",
        metadata: [
          "producer_kind": .string("server"), "producer_instance": .string("spoof"),
          "owning_server": .string("owner"), "epoch": .string("epoch"),
        ]))
    #expect(event.draft.metadata["producer_kind"] == .string("client"))
    #expect(event.draft.metadata["producer_instance"] != .string("spoof"))
    #expect(event.draft.metadata["owning_server"] == nil)
    #expect(event.draft.metadata["epoch"] == nil)
  }

  @Test
  func reclassificationPreservesAttributionEvenWithTinyLimits() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let started = try store.append(
      ActivityEventDraft(
        id: "native", category: .git, eventType: "git.started", severity: .info,
        status: .started, summary: "Started", attentionState: .unread))
    let limited = ActivityEventStore(
      database: database,
      redactor: ActivityEventRedactor(
        limits: ActivityEventRedactionLimits(
          summaryCharacters: 20, messageCharacters: 20,
          metadataStringCharacters: 1, metadataJSONBytes: 1)))
    let updated = try limited.reclassify(
      ActivityEventReclassification(
        eventID: "native", expectedCategory: .git, eventType: "git.done",
        severity: .success, status: .succeeded, summary: "Finished",
        metadata: [
          "producer_kind": .string("server"), "epoch": .string("spoof"),
          "payload": .string(String(repeating: "x", count: 100)),
        ]))
    #expect(updated.draft.metadata["producer_kind"] == .string("client"))
    #expect(
      updated.draft.metadata["producer_instance"] == started.draft.metadata["producer_instance"])
    #expect(updated.draft.metadata["epoch"] == nil)
    #expect(updated.draft.metadata["payload"] == nil)
    #expect(updated.draft.attentionState == .unread)
    #expect(updated.draft.occurredAt == started.draft.occurredAt)
  }

  @Test
  func legacyReclassificationRemainsLegacyAndServerOutcomeCannotBeOverwritten() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    for id in ["legacy", "server"] {
      _ = try store.append(
        ActivityEventDraft(
          id: id, category: .git, eventType: "git.started", severity: .info,
          status: .started, summary: "Started"))
    }
    try database.queue.write { db in
      try db.execute(sql: "UPDATE activity_events SET metadata='{}' WHERE id='legacy'")
      try db.execute(
        sql: "UPDATE activity_events SET metadata=? WHERE id='server'",
        arguments: [
          "{\"producer_kind\":\"server\",\"producer_instance\":\"epoch\",\"owning_server\":\"owner\",\"epoch\":\"epoch\"}"
        ])
    }
    let legacy = try store.reclassify(
      ActivityEventReclassification(
        eventID: "legacy", expectedCategory: .git, eventType: "git.done",
        severity: .success, status: .succeeded, summary: "Finished",
        metadata: ["producer_kind": .string("client")]))
    #expect(legacy.draft.metadata["producer_kind"] == nil)
    #expect(throws: ActivityEventStoreReclassificationError.foreignProducer) {
      try store.reclassify(
        ActivityEventReclassification(
          eventID: "server", expectedCategory: .git, eventType: "git.done",
          severity: .success, status: .succeeded, summary: "Finished"))
    }
    #expect(try store.recent(limit: 10).first { $0.draft.id == "server" }?.draft.status == .started)
  }
}
