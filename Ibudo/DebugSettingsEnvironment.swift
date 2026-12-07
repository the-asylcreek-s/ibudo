import Foundation
import IbudoStorage

enum DebugSettingsEnvironment {
  #if DEBUG
    /// Tests redirect the root here rather than with `setenv`: libghostty keeps its own
    /// copy of the process environment from `ghostty_init`, and a later `setenv` can
    /// free the memory that copy still points to.
    nonisolated(unsafe) static var testingRoot: URL?
  #endif

  static func root(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
    #if DEBUG
      if let testingRoot { return testingRoot.standardizedFileURL }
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
