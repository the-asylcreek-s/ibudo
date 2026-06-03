import Foundation

public struct DatabasePathResolver {
  private let explicitDatabaseURL: URL?
  private let fileManager: FileManager

  public static func production(fileManager: FileManager = .default) -> DatabasePathResolver {
    DatabasePathResolver(explicitDatabaseURL: nil, fileManager: fileManager)
  }

  public static func testing(
    databaseURL: URL,
    fileManager: FileManager = .default
  ) -> DatabasePathResolver {
    DatabasePathResolver(explicitDatabaseURL: databaseURL, fileManager: fileManager)
  }

  private init(explicitDatabaseURL: URL?, fileManager: FileManager) {
    self.explicitDatabaseURL = explicitDatabaseURL
    self.fileManager = fileManager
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

    return applicationSupportURL
      .appendingPathComponent("Ibudo", isDirectory: true)
      .appendingPathComponent("ibudo.sqlite", isDirectory: false)
  }

  public func createDatabaseDirectoryIfNeeded() throws {
    let directoryURL = try databaseURL().deletingLastPathComponent()
    try fileManager.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true
    )
  }
}
