import Foundation

public struct DiagnosticsPathResolver: Sendable {
  public let homeDirectory: URL

  public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
    self.homeDirectory = homeDirectory
  }

  public var runtimeTraceURL: URL {
    homeDirectory
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Logs", isDirectory: true)
      .appendingPathComponent("Ibudo", isDirectory: true)
      .appendingPathComponent("runtime.trace.ndjson")
  }
}
