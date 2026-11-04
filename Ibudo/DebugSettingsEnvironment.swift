import Foundation
import IbudoStorage

enum DebugSettingsEnvironment {
  static func root(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
    #if DEBUG
      guard let path = environment["IBUDO_DEBUG_SETTINGS_ROOT"], path.hasPrefix("/") else {
        return nil
      }
      return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    #else
      return nil
    #endif
  }

  static func configurationBootstrapper() -> ConfigurationBootstrapper {
    guard let root = root() else { return ConfigurationBootstrapper() }
    return ConfigurationBootstrapper(
      pathResolver: .testing(
        configRootURL: root.appendingPathComponent("config", isDirectory: true)))
  }
}
