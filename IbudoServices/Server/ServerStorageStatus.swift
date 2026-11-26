import IbudoCore

public struct ServerStorageStatus: Decodable, Sendable {
  public static let method = "storage.status"

  public let recovered: Bool?
  public let databaseGeneration: String?
  public let schemaVersion: Int
  public let appliedMigrationVersions: [Int]
  public let tableCount: Int
  public let rowCounts: [String: Int]?

  public static func read(
    client: ServerServiceClient, owner: ServerIdentity, includeRowCounts: Bool = false
  ) async throws -> Self {
    let result: ServerServiceResult<Self> = try await client.executeForLocalOwner(
      method: method, payload: Request(includeRowCounts: includeRowCounts), identity: owner)
    let status = result.value
    guard status.appliedMigrationVersions.count <= 256,
      status.appliedMigrationVersions.last == status.schemaVersion,
      (0...DatabaseDiagnosticsReport.knownTables.count).contains(status.tableCount),
      status.rowCounts?.values.allSatisfy({ $0 >= 0 }) ?? !includeRowCounts
    else { throw ServerServiceError.invalidResponse }
    return status
  }

  private struct Request: Encodable, Sendable { let includeRowCounts: Bool }
}
