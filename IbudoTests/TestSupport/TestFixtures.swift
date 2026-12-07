import Foundation
import GRDB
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
    primaryActionTitle: String = "Open Command",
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
      _ = try MigrationRunner(migrations: [
        .initialSchema, .commandUsageSchema, .activityEventsSchema, .workspaceSessionSchema,
        .sessionResetCleanup,
      ]).migrate(database)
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

extension ActivityEventSink {
  func recent(limit: Int, filter: ActivityEventFilter = ActivityEventFilter()) throws
    -> [ActivityEventRecord]
  {
    try XCTUnwrap(self as? ActivityEventStore).recent(limit: limit, filter: filter)
  }

  func count(filter: ActivityEventFilter = ActivityEventFilter()) throws -> Int {
    try XCTUnwrap(self as? ActivityEventStore).count(filter: filter)
  }
}
