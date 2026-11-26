import Foundation

public struct DatabasePathResolver {
  public static let hostDatabaseFileName = "server.sqlite"

  private let explicitDatabaseURL: URL?
  private let fileManager: FileManager
  private let storageNamespace: String

  public static func production(
    fileManager: FileManager = .default,
    storageNamespace: String = "Ibudo"
  ) -> DatabasePathResolver {
    DatabasePathResolver(
      explicitDatabaseURL: nil,
      fileManager: fileManager,
      storageNamespace: storageNamespace
    )
  }

  public static func testing(
    databaseURL: URL,
    fileManager: FileManager = .default
  ) -> DatabasePathResolver {
    DatabasePathResolver(
      explicitDatabaseURL: databaseURL,
      fileManager: fileManager,
      storageNamespace: "Ibudo"
    )
  }

  public func databaseURL() throws -> URL {
    if let explicitDatabaseURL {
      return explicitDatabaseURL
    }

    let applicationSupportURL = try fileManager.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    )

    return
      applicationSupportURL
      .appendingPathComponent(storageNamespace, isDirectory: true)
      .appendingPathComponent(Self.hostDatabaseFileName, isDirectory: false)
  }

  public func createDatabaseDirectoryIfNeeded() throws {
    let directoryURL = try databaseURL().deletingLastPathComponent()
    try fileManager.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true
    )
  }
}
