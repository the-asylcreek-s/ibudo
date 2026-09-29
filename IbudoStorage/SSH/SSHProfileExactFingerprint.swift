import CryptoKit
import Foundation
import GRDB

enum SSHProfileExactFingerprint {
  static let chunkByteCount = 4_096

  static func digest(
    id: UUID,
    in db: Database,
    observe: @escaping (SSHProfileRecoveryReadObservation) -> Void
  ) throws -> String? {
    guard
      try Bool.fetchOne(
        db,
        sql: "SELECT EXISTS(SELECT 1 FROM ssh_profiles WHERE id = ?)",
        arguments: [id.uuidString]) == true
    else { return nil }
    var builder = Builder(database: db, observe: observe)
    try builder.appendRow(
      table: "ssh_profiles",
      predicate: "id = ?",
      arguments: [id.uuidString],
      columns: parentColumns)
    for child in childColumns {
      try builder.appendChildren(
        table: child.table,
        profileID: id.uuidString,
        columns: child.columns,
        orderBy: child.orderBy)
    }
    return builder.finalize()
  }

  private static let parentColumns = [
    "id", "profile_revision", "display_name", "address", "username", "port",
    "authentication_mode", "identities_only", "add_keys_to_agent",
    "permit_local_command", "local_command", "proxy_command", "connect_timeout",
    "strict_host_key_checking", "user_known_hosts_file", "log_level", "is_favorite", "source_id",
    "source_host_selector", "source_declaration_start_line", "source_declaration_end_line",
    "source_kind", "source_importer_version", "created_at", "updated_at",
    "last_successful_connection_at", "last_launch_attempt_at",
  ]

  private static let childColumns: [(table: String, columns: [String], orderBy: String)] = [
    ("ssh_profile_identity_files", ["profile_id", "position", "path"], "position, rowid"),
    ("ssh_profile_tags", ["profile_id", "position", "tag"], "position, rowid"),
    (
      "ssh_profile_credential_links",
      ["profile_id", "purpose", "credential_id"],
      "purpose, rowid"
    ),
    (
      "ssh_profile_credential_links_legacy_invalid",
      ["profile_id", "position", "credential_id"],
      "position, rowid"
    ),
    ("ssh_profile_set_env", ["profile_id", "position", "name", "value"], "position, rowid"),
    (
      "ssh_profile_provenance_spans",
      ["profile_id", "position", "source_id", "start_line", "end_line"],
      "position, rowid"
    ),
  ]

  private struct Builder {
    let database: Database
    let observe: (SSHProfileRecoveryReadObservation) -> Void
    private var hasher = SHA256()

    init(database: Database, observe: @escaping (SSHProfileRecoveryReadObservation) -> Void) {
      self.database = database
      self.observe = observe
    }

    mutating func appendChildren(
      table: String,
      profileID: String,
      columns: [String],
      orderBy: String
    ) throws {
      append(table)
      let cursor = try Int64.fetchCursor(
        database,
        sql: "SELECT rowid FROM \(table) WHERE profile_id = ? ORDER BY \(orderBy)",
        arguments: [profileID])
      var count = 0
      while let rowID = try cursor.next() {
        append("row")
        try appendRow(
          table: table,
          predicate: "rowid = ?",
          arguments: [rowID],
          columns: columns)
        count += 1
      }
      append("count")
      append(String(count))
    }

    mutating func appendRow(
      table: String,
      predicate: String,
      arguments: StatementArguments,
      columns: [String]
    ) throws {
      for column in columns {
        append(column)
        try appendValue(
          table: table,
          predicate: predicate,
          arguments: arguments,
          column: column)
      }
    }

    mutating func appendValue(
      table: String,
      predicate: String,
      arguments: StatementArguments,
      column: String
    ) throws {
      let metadata = try Row.fetchOne(
        database,
        sql: """
          SELECT typeof(\(column)) AS storage_class,
                 length(CAST(\(column) AS BLOB)) AS byte_count
          FROM \(table) WHERE \(predicate)
          """,
        arguments: arguments)
      guard let metadata else {
        throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "Missing fingerprint row")
      }
      let storageClass = metadata["storage_class"] as String
      let byteCount = metadata["byte_count"] as Int64?
      append(storageClass)
      append(String(byteCount ?? -1))
      switch storageClass {
      case "null":
        return
      case "integer", "real":
        let row = try Row.fetchOne(
          database,
          sql: "SELECT \(column) AS value FROM \(table) WHERE \(predicate)",
          arguments: arguments)
        guard let row else {
          throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "Missing fingerprint value")
        }
        append(row["value"] as DatabaseValue)
      case "text", "blob":
        guard let byteCount else {
          throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "Missing fingerprint length")
        }
        var offset: Int64 = 1
        while offset <= byteCount {
          let chunk =
            try Data.fetchOne(
              database,
              sql: """
                SELECT substr(CAST(\(column) AS BLOB), ?, ?)
                FROM \(table) WHERE \(predicate)
                """,
              arguments: [offset, SSHProfileExactFingerprint.chunkByteCount] + arguments) ?? Data()
          guard !chunk.isEmpty else {
            throw DatabaseError(
              resultCode: .SQLITE_CORRUPT, message: "Incomplete fingerprint value")
          }
          observe(.fingerprintChunk(byteCount: chunk.count))
          update(chunk)
          offset += Int64(chunk.count)
        }
      default:
        throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "Unknown SQLite storage class")
      }
    }

    mutating func append(_ value: String) {
      update(Data(value.utf8))
    }

    mutating func append(_ value: DatabaseValue) {
      switch value.storage {
      case .null:
        append("null")
      case .int64(let value):
        append(String(value))
      case .double(let value):
        append(String(value.bitPattern))
      case .string, .blob:
        preconditionFailure("Variable-size values must be streamed")
      }
    }

    mutating func update(_ data: Data) {
      hasher.update(data: Data("\(data.count):".utf8))
      hasher.update(data: data)
    }

    mutating func finalize() -> String {
      Data(hasher.finalize()).base64EncodedString()
    }
  }
}
