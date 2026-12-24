import Foundation
import GRDB
import IbudoAppShell
import IbudoCommands
import IbudoCore
@testable import IbudoStorage
import os
import XCTest

enum RootSearchRowFixture {
  static func action(
    actionID: ActionID = "diagnostics.copy_action_context",
    title: String = "Copy Action Context",
    subtitle: String? = "Diagnostics",
    category: String = "System",
    context: ActionContext = .workspace,
    shortcut: ShortcutDisplay? = nil,
    primaryActionTitle: String = "Run",
    secondaryActions: [RootSearchAction]? = nil,
    actionCategory: ActionCategory? = nil
  ) -> RootSearchRow {
    let fallbackSecondaryActions = [
      RootSearchAction(title: "Actions", actionID: nil, enabled: false)
    ]

    return RootSearchRow(
      id: "action:\(actionID.rawValue)",
      kind: .action,
      title: title,
      subtitle: subtitle,
      category: category,
      typeLabel: RootSearchResultKind.action.typeLabel,
      actionID: actionID,
      context: context,
      shortcut: shortcut,
      primaryAction: RootSearchAction(
        title: primaryActionTitle,
        actionID: actionID,
        enabled: true
      ),
      secondaryActions: secondaryActions ?? fallbackSecondaryActions,
      actionCategory: actionCategory
    )
  }
}

enum StorageTestFixture {
  private static let directoryPrefix = "ibudo-fixture-databases-"

  // One directory per test process, removed when the process exits. A crashed run
  // cannot remove its own, so the first use also removes directories of dead processes.
  private static let databaseDirectory: URL = {
    let fileManager = FileManager.default
    let temporary = fileManager.temporaryDirectory
    for name in (try? fileManager.contentsOfDirectory(atPath: temporary.path)) ?? []
    where name.hasPrefix(directoryPrefix) {
      guard let pid = pid_t(name.dropFirst(directoryPrefix.count)), pid > 0,
        kill(pid, 0) != 0, errno == ESRCH
      else { continue }
      try? fileManager.removeItem(at: temporary.appendingPathComponent(name))
    }
    atexit { try? FileManager.default.removeItem(at: StorageTestFixture.databaseDirectory) }
    return temporary.appendingPathComponent("\(directoryPrefix)\(getpid())", isDirectory: true)
  }()

  /// A path for a new database that is removed with the test process.
  static func temporaryDatabaseURL() throws -> URL {
    try FileManager.default.createDirectory(
      at: databaseDirectory, withIntermediateDirectories: true)
    let name = UUID().uuidString
    return databaseDirectory.appendingPathComponent(name).appendingPathExtension("sqlite")
  }

  private static let templateDatabaseURL = OSAllocatedUnfairLock<URL?>(initialState: nil)

  private static func migratedTemplateURL() throws -> URL {
    try templateDatabaseURL.withLock { cached in
      if let existing = cached, FileManager.default.fileExists(atPath: existing.path) {
        return existing
      }
      let url = try temporaryDatabaseURL()
      let database = try AppDatabase.open(at: url)
      _ = try MigrationRunner(migrations: ClientDatabase.migrations).migrate(database)
      try database.queue.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
      }
      try database.close()
      for suffix in ["-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: url.path + suffix)
      }
      cached = url
      return url
    }
  }

  static func migratedDatabase() throws -> AppDatabase {
    let template = try migratedTemplateURL()
    let destination = try temporaryDatabaseURL()
    try FileManager.default.copyItem(at: template, to: destination)
    return try AppDatabase.open(at: destination)
  }
}

extension SSHPaneLaunchIdentity {
  static func testProfile(
    address: String = "prod",
    username: String? = nil,
    port: UInt16? = nil
  ) -> Self {
    try! Self(
      profile: SSHProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        displayName: address, address: address, username: username, port: port,
        createdAt: .distantPast, updatedAt: .distantPast))
  }
}

enum SSHProfileActionFixture {
  static let profiles: [SSHProfile] = ["prod", "first", "second", "127.0.0.1"].enumerated().map {
    index, address in
    try! SSHProfile(
      id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index + 1)")!,
      displayName: address, address: address,
      username: address == "127.0.0.1" ? "debug-user" : nil,
      port: address == "127.0.0.1" ? 1 : nil,
      createdAt: .distantPast, updatedAt: .distantPast)
  }

  static func read(_ id: UUID) -> SSHProfileReadResult? {
    profiles.first { $0.id == id }.map(SSHProfileReadResult.valid)
  }

  static func profile(address: String = "prod") -> SSHProfile {
    profiles.first { $0.address == address }!
  }

  static func request(address: String = "prod") -> ActionRequest {
    let profile = profile(address: address)
    return ActionRequest(
      id: "ssh.connect_profile", payload: ["profile_id": .string(profile.id.uuidString)])
  }
}

/// Keeps activity events in memory, applying the same redaction and producer attribution the
/// server applies. Newest first; no retention pruning.
final class InMemoryActivityEventSink: ActivityEventSink, @unchecked Sendable {
  private static let producerKeys: Set<String> = [
    "producer_kind", "producer_instance", "owning_server", "epoch",
  ]
  private let producerInstance = UUID().uuidString
  private let redactor = ActivityEventRedactor()
  private let lock = NSLock()
  private var records: [ActivityEventRecord] = []
  private var submissionError: (any Error)?

  /// Makes every later `submit` throw, to exercise write-failure handling.
  func failSubmissions(with error: any Error) {
    lock.withLock { submissionError = error }
  }

  @discardableResult
  func append(_ draft: ActivityEventDraft) throws -> ActivityEventRecord {
    try append([draft])[0]
  }

  @discardableResult
  func append(_ drafts: [ActivityEventDraft]) throws -> [ActivityEventRecord] {
    let appended = try drafts.map { draft -> ActivityEventRecord in
      let sanitized = try redactor.sanitize(draft)
      var metadata = sanitized.metadata.filter { !Self.producerKeys.contains($0.key) }
      metadata["producer_kind"] = .string("client")
      metadata["producer_instance"] = .string(producerInstance)
      return ActivityEventRecord(draft: Self.draft(sanitized, metadata: metadata))
    }
    lock.withLock { records.append(contentsOf: appended) }
    return appended
  }

  func event(id: String) -> ActivityEventRecord? {
    lock.withLock { records.first { $0.draft.id == id } }
  }

  func recent(limit: Int, filter: ActivityEventFilter = ActivityEventFilter()) -> [ActivityEventRecord] {
    guard limit > 0 else { return [] }
    return Array(filtered(filter).prefix(limit))
  }

  func count(filter: ActivityEventFilter = ActivityEventFilter()) -> Int {
    filtered(filter).count
  }

  func submit(_ draft: ActivityEventDraft) throws {
    if let error = lock.withLock({ submissionError }) { throw error }
    try append(draft)
  }

  func submitReclassification(
    _ update: ActivityEventReclassification, keepingDisplayName: Bool
  ) throws {
    let update =
      keepingDisplayName ? update.retainingDisplayName(from: event(id: update.eventID)) : update
    guard let existing = event(id: update.eventID)?.draft,
      existing.category == update.expectedCategory,
      existing.metadata["producer_kind"] != .string("server")
    else { throw ReclassificationError.rejected }
    let attribution = existing.metadata.filter { Self.producerKeys.contains($0.key) }
    let metadata = update.metadata.filter { !Self.producerKeys.contains($0.key) }
      .merging(attribution) { _, old in old }
    let draft = try redactor.sanitize(
      ActivityEventDraft(
        id: existing.id, occurredAt: existing.occurredAt, category: existing.category,
        eventType: update.eventType, severity: update.severity, status: update.status,
        summary: update.summary, message: update.message ?? existing.message,
        actionID: existing.actionID, diagnosticCode: update.diagnosticCode,
        recovery: update.recovery ?? existing.recovery,
        durationMS: update.durationMS ?? existing.durationMS,
        attentionState: existing.attentionState, context: existing.context,
        metadata: metadata, traceID: existing.traceID, spanID: existing.spanID))
    lock.withLock {
      if let index = records.firstIndex(where: { $0.draft.id == existing.id }) {
        records[index] = ActivityEventRecord(draft: draft)
      }
    }
  }

  func readEvent(id: String) async throws -> ActivityEventRecord? { event(id: id) }

  func failedDiagnostics() async throws -> [FailedActivityDiagnosticsReport] {
    recent(
      limit: FailedActivityDiagnosticsReport.maximumCount,
      filter: ActivityEventFilter(status: .failed)
    ).map(FailedActivityDiagnosticsReport.init(event:))
  }

  func drain() async {}

  private enum ReclassificationError: Error { case rejected }

  private static func draft(
    _ draft: ActivityEventDraft, metadata: [String: ActivityMetadataValue]
  ) -> ActivityEventDraft {
    ActivityEventDraft(
      id: draft.id, occurredAt: draft.occurredAt, category: draft.category,
      eventType: draft.eventType, severity: draft.severity, status: draft.status,
      summary: draft.summary, message: draft.message, actionID: draft.actionID,
      diagnosticCode: draft.diagnosticCode, recovery: draft.recovery,
      durationMS: draft.durationMS, attentionState: draft.attentionState,
      context: draft.context, metadata: metadata, traceID: draft.traceID, spanID: draft.spanID)
  }

  private func filtered(_ filter: ActivityEventFilter) -> [ActivityEventRecord] {
    lock.withLock { records }.filter { record in
      let draft = record.draft
      return (filter.category.map { $0 == draft.category } ?? true)
        && (filter.severity.map { $0 == draft.severity } ?? true)
        && (filter.status.map { $0 == draft.status } ?? true)
        && (filter.actionID.map { $0 == draft.actionID } ?? true)
        && (filter.paneID.map { $0 == draft.context.paneID } ?? true)
        && (filter.repoPath.map { $0 == draft.context.repoPath } ?? true)
        && (filter.hostAlias.map { $0 == draft.context.hostAlias } ?? true)
        && (filter.since.map { draft.occurredAt >= $0 } ?? true)
        && (filter.until.map { draft.occurredAt <= $0 } ?? true)
    }.sorted {
      ($0.draft.occurredAt, $0.draft.id) > ($1.draft.occurredAt, $1.draft.id)
    }
  }
}

extension ActivityEventSink {
  func recent(limit: Int, filter: ActivityEventFilter = ActivityEventFilter()) throws
    -> [ActivityEventRecord]
  {
    try XCTUnwrap(self as? InMemoryActivityEventSink).recent(limit: limit, filter: filter)
  }

  func count(filter: ActivityEventFilter = ActivityEventFilter()) throws -> Int {
    try XCTUnwrap(self as? InMemoryActivityEventSink).count(filter: filter)
  }
}

/// Records the refusals a palette hands to notifications, in place of posting them.
@MainActor
final class PaletteRefusals {
  private(set) var messages: [String] = []
  var last: String? { messages.last }

  init(_ palette: CommandPaletteController) {
    palette.presentRefusal = { [weak self] message, _ in self?.messages.append(message) }
  }
}
