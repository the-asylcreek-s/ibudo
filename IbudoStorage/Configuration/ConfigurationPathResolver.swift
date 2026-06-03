import Foundation

public struct ConfigurationPaths: Equatable, Sendable {
  public let configURL: URL
  public let keymapURL: URL

  public init(configURL: URL, keymapURL: URL) {
    self.configURL = configURL
    self.keymapURL = keymapURL
  }
}

public struct ConfigurationPathResolver {
  private let explicitConfigRootURL: URL?
  private let fileManager: FileManager

  public static func production(fileManager: FileManager = .default) -> ConfigurationPathResolver {
    ConfigurationPathResolver(explicitConfigRootURL: nil, fileManager: fileManager)
  }

  public static func testing(
    configRootURL: URL,
    fileManager: FileManager = .default
  ) -> ConfigurationPathResolver {
    ConfigurationPathResolver(explicitConfigRootURL: configRootURL, fileManager: fileManager)
  }

  public func paths() throws -> ConfigurationPaths {
    let rootURL: URL
    if let explicitConfigRootURL {
      rootURL = explicitConfigRootURL
    } else {
      rootURL = fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent(".config", isDirectory: true)
        .appendingPathComponent("ibudo", isDirectory: true)
    }

    return ConfigurationPaths(
      configURL: rootURL.appendingPathComponent("config.toml", isDirectory: false),
      keymapURL: rootURL.appendingPathComponent("keymap.jsonc", isDirectory: false)
    )
  }

  public func createConfigDirectoryIfNeeded() throws {
    try fileManager.createDirectory(
      at: paths().configURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
  }
}
