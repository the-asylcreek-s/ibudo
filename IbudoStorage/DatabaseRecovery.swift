import Foundation

public struct DatabaseRecoveryRecord: Equatable, Sendable {
  public let originalDatabaseURL: URL
  public let movedDatabaseURL: URL
  public let metadataURL: URL
  public let reason: String
  public let createdAt: Date
}

public enum DatabaseRecoveryError: Error, Equatable {
  case unavailable
}

public struct DatabaseRecovery {
  private let fileManager: FileManager
  private let clock: () -> Date

  public init(
    fileManager: FileManager = .default,
    clock: @escaping () -> Date = Date.init
  ) {
    self.fileManager = fileManager
    self.clock = clock
  }

  public func canRecover(_ error: Error) -> Bool {
    let description = String(describing: error)

    return description.localizedCaseInsensitiveContains("file is not a database")
      || description.localizedCaseInsensitiveContains("database disk image is malformed")
      || description.localizedCaseInsensitiveContains("SQLite error 26")
  }

  public func moveAside(databaseURL: URL, reason: String) throws -> DatabaseRecoveryRecord {
    let createdAt = clock()
    let recoveryDirectoryURL =
      databaseURL
      .deletingLastPathComponent()
      .appendingPathComponent("Recovered", isDirectory: true)
    let recoveryID = "\(Int(createdAt.timeIntervalSince1970))-\(UUID().uuidString)"
    let movedDatabaseURL =
      recoveryDirectoryURL
      .appendingPathComponent(recoveryID)
      .appendingPathExtension(databaseURL.pathExtension)
    let metadataURL =
      recoveryDirectoryURL
      .appendingPathComponent(recoveryID)
      .appendingPathExtension("json")

    try fileManager.createDirectory(
      at: recoveryDirectoryURL,
      withIntermediateDirectories: true
    )
    try fileManager.moveItem(at: databaseURL, to: movedDatabaseURL)

    let record = DatabaseRecoveryRecord(
      originalDatabaseURL: databaseURL,
      movedDatabaseURL: movedDatabaseURL,
      metadataURL: metadataURL,
      reason: reason,
      createdAt: createdAt
    )
    let metadata = DatabaseRecoveryMetadata(record: record)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(metadata).write(to: metadataURL)

    return record
  }
}

private struct DatabaseRecoveryMetadata: Encodable {
  let originalDatabasePath: String
  let movedDatabasePath: String
  let reason: String
  let createdAt: Date

  init(record: DatabaseRecoveryRecord) {
    originalDatabasePath = record.originalDatabaseURL.path
    movedDatabasePath = record.movedDatabaseURL.path
    reason = record.reason
    createdAt = record.createdAt
  }
}
