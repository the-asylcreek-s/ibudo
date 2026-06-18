import Foundation

public struct DiagnosticsPathResolver: Sendable {
  public let homeDirectory: URL
  public let storageNamespace: String

  public init(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    storageNamespace: String = "Ibudo"
  ) {
    self.homeDirectory = homeDirectory
    self.storageNamespace = storageNamespace
  }

  public var runtimeTraceURL: URL {
    homeDirectory
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Logs", isDirectory: true)
      .appendingPathComponent(storageNamespace, isDirectory: true)
      .appendingPathComponent("runtime.trace.ndjson")
  }
}
