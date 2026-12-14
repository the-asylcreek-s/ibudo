import Foundation

@testable import IbudoStorage

enum StorageTestFixture {
  static func migratedDatabase() throws -> AppDatabase {
    let databaseURL = temporaryDatabaseURL()
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    return database
  }

  /// One window, workspace and tab (`window-1`, `workspace-1`, `tab-1`) holding the given panes.
  static func sessionRows(paneIDs: [String]) -> SessionRowSnapshot {
    SessionRowSnapshot(
      windows: [SessionWindowRow(id: "window-1", payload: "{}", updatedAt: .distantPast)],
      workspaces: [
        SessionWorkspaceRow(
          id: "workspace-1", windowID: "window-1", position: 0, payload: "{}",
          updatedAt: .distantPast)
      ],
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: "tab-1", windowID: "window-1", workspaceID: "workspace-1", position: 0,
          payload: "{}", updatedAt: .distantPast)
      ],
      paneTabs: paneIDs.enumerated().map { position, id in
        SessionPaneTabRow(
          id: id, workspaceTabID: "tab-1", position: position, kind: "terminal", payload: "{}",
          updatedAt: .distantPast)
      },
      layoutSnapshots: [], updatedAt: .distantPast)
  }

  static func temporaryDatabaseURL() -> URL {
    processDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
  }

  static func temporaryDirectoryURL() -> URL {
    processDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  }

  private static let directoryPrefix = "ibudo-storage-fixtures-"

  // One directory per test process, removed when the process exits. A crashed run
  // cannot remove its own, so the first use also removes directories of dead processes.
  private static let processDirectory: URL = {
    let fileManager = FileManager.default
    let temporary = fileManager.temporaryDirectory
    for name in (try? fileManager.contentsOfDirectory(atPath: temporary.path)) ?? []
    where name.hasPrefix(directoryPrefix) {
      guard let pid = pid_t(name.dropFirst(directoryPrefix.count)), pid > 0,
        kill(pid, 0) != 0, errno == ESRCH
      else { continue }
      try? fileManager.removeItem(at: temporary.appendingPathComponent(name))
    }
    let directory = temporary.appendingPathComponent(
      "\(directoryPrefix)\(getpid())", isDirectory: true)
    try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: StorageTestFixture.processDirectory) }
    return directory
  }()
}
