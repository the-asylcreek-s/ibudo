import Foundation

public struct DatabaseServerReadiness: Codable, Equatable, Sendable {
  public let databasePath: String
  public let installationID: String
  public let schemaVersion: Int
  public let databaseGeneration: String

  public init(
    databasePath: String, installationID: String, schemaVersion: Int, databaseGeneration: String
  ) {
    self.databasePath = databasePath
    self.installationID = installationID
    self.schemaVersion = schemaVersion
    self.databaseGeneration = databaseGeneration
  }
}

extension DatabaseBootstrapResult {
  /// Publish only while this result still describes the bootstrapped database.
  public func publishServerReadiness(installationID: String) throws -> DatabaseServerReadiness {
    let lease = try DatabaseAccessLease(databaseURL: databaseURL)
    defer { withExtendedLifetime(lease) {} }
    let generationURL = URL(fileURLWithPath: databaseURL.path + ".generation")
    guard
      try String(contentsOf: generationURL, encoding: .utf8) == databaseGeneration,
      !installationID.isEmpty
    else {
      throw CocoaError(.fileReadUnknown)
    }
    let readiness = DatabaseServerReadiness(
      databasePath: databaseURL.path, installationID: installationID,
      schemaVersion: schemaVersion, databaseGeneration: databaseGeneration)
    let url = URL(fileURLWithPath: databaseURL.path + ".readiness.json")
    try JSONEncoder().encode(readiness).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    return readiness
  }
}
